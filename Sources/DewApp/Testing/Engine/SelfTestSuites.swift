#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreBluetooth
import CoreLocation
import DewCore
import DewEngine
import Security

private final class WidgetWatch { var seen: [ObjectIdentifier: String] = [:] }

private final class WidgetWindowsSeen { var windows: [ObjectIdentifier: NSWindow] = [:] }

@MainActor private final class ModalsSeen { var modals: [String] = []; var timer: Timer? }

/// Counts this process's calls to macOS's `+[ASAuthorizationWebBrowserPublicKeyCredentialManager
/// isDeviceConfiguredForPasskeys]` (macOS 26.2+): a synchronous XPC round trip to AuthenticationServices' agent, made
/// by Chromium on the thread that asks (its UI thread, Dew's main thread). Installed once, for the rest of the run; the
/// real method still answers.
private final class SystemPasskeyChecks: @unchecked Sendable {
  static let shared = SystemPasskeyChecks()
  private let lock = NSLock()
  private var calls = 0
  /// nil: not tried yet; false: this macOS has no such method (before 26.2), so nothing asks it.
  private var installed: Bool?

  var count: Int { lock.withLock { calls } }

  func install() -> Bool {
    lock.withLock {
      if let installed { return installed }
      let selector = NSSelectorFromString("isDeviceConfiguredForPasskeys")
      if NSClassFromString("ASAuthorizationWebBrowserPublicKeyCredentialManager") == nil {
        _ = dlopen("/System/Library/Frameworks/AuthenticationServices.framework/AuthenticationServices", RTLD_LAZY)
      }
      guard let cls = NSClassFromString("ASAuthorizationWebBrowserPublicKeyCredentialManager"),
            let method = class_getClassMethod(cls, selector) else {
        installed = false
        return false
      }
      typealias Original = @convention(c) (AnyObject, Selector) -> Bool
      let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
      let counted: @convention(block) (AnyObject) -> Bool = { [unowned self] receiver in
        self.lock.withLock { self.calls += 1 }
        return original(receiver, selector)
      }
      method_setImplementation(method, imp_implementationWithBlock(counted))
      installed = true
      return true
    }
  }

  /// This app is signed with Apple's browser passkey entitlement, which turns on Chromium's system passkey sheet.
  static var browserPasskeyEntitled: Bool {
    guard let task = SecTaskCreateFromSelf(nil) else { return false }
    return SecTaskCopyValueForEntitlement(task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil) != nil
  }
}

// Engine self-test suites. Each check records pass/fail/env-blocked with details; metrics go to the report.
extension SelfTestRunner {
  // MARK: Helpers

  /// Polls window captures until the pixel at page point (x, y) satisfies `test`. Returns elapsed ms. The host view may
  /// not be in a window yet (a host can add it in a later layout pass, 38–56 ms after the window is shown): waits for
  /// it within the same timeout. `requireWindow: false` restores the old behavior (give up at once without a window)
  /// for the hostloop comparison.
  func waitPixel(_ h: any BrowserHandle, x: CGFloat, y: CGFloat, timeout: TimeInterval = 5, requireWindow: Bool = true,
                 _ test: @escaping (NSColor?) -> Bool) async -> Double? {
    let t0 = Date()
    if requireWindow, h.view.window == nil {
      _ = await waitUntil(timeout, interval: 0.005) { h.view.window != nil }
    }
    guard let w = h.view.window else { return nil }
    let ok = await waitUntil(timeout, interval: 0.016) {
      guard let img = WindowCapture.capture(w) else { return false }
      return test(WindowCapture.pixel(img, in: w, at: self.windowPoint(h, x: x, y: y)))
    }
    return ok ? Date().timeIntervalSince(t0) * 1000 : nil
  }

  // Captures are color-managed (display profile), so compare dominant channels rather than exact values.
  /// Microphone capture needs this build's macOS permission (CoreAudio input); without it the engine refuses the mic.
  var micBlocked: Bool { DewEngineBootstrap.systemMediaPermissions()["microphone"] != "authorized" }
  func micCheck(_ name: String, _ ok: Bool, _ detail: String) {
    if micBlocked { envBlocked(name, "macOS microphone permission for this build: \(DewEngineBootstrap.systemMediaPermissions()["microphone"] ?? "?") — \(detail)") } else { check(name, ok, detail) }
  }

  func isBlue(_ c: NSColor?) -> Bool { guard let c else { return false }; return c.blueComponent > c.redComponent + 0.3 && c.blueComponent > c.greenComponent + 0.2 }
  func isGreen(_ c: NSColor?) -> Bool { guard let c else { return false }; return c.greenComponent > c.redComponent + 0.25 && c.greenComponent > c.blueComponent + 0.15 }

  func evalWait(_ h: any BrowserHandle, _ js: String, equals expected: String, timeout: TimeInterval = 5) async -> String? {
    var last: String?
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      last = await eval(h, js)
      if last == expected { return last }
      await sleepSeconds(0.05)
    }
    return last
  }

  func median(_ xs: [Double]) -> Double {
    guard !xs.isEmpty else { return -1 }
    let s = xs.sorted()
    return s[s.count / 2]
  }

  // MARK: core (M-E1)

  func suiteCore() async {
    let ghostKeysBefore = DewEngineBootstrap.diagnostics(engine)["unintendedGhostKeyCount"] as? Int ?? 0
    // First paint.
    let t0 = Date()
    let a = harness.newTab(url: fixture("basic.html"))
    let firstPaint = await waitPixel(a.handle, x: 40, y: 40, timeout: 8) { self.isBlue($0) }
    let createToPaint = Date().timeIntervalSince(t0) * 1000
    metrics["core.firstPaintMs"] = createToPaint
    check("first-paint", firstPaint != nil, "create→first blue pixel \(Int(createToPaint)) ms")
    _ = await waitLoaded(a.handle)

    // Second tab + visibility.
    let b = harness.newTab(url: fixture("basic2.html"))
    _ = await waitLoaded(b.handle)
    let greenMs = await waitPixel(b.handle, x: 600, y: 300, timeout: 8) { self.isGreen($0) }
    check("second-tab-paints", greenMs != nil, "ms=\(greenMs ?? -1)")
    let visA = await eval(a.handle, "document.visibilityState")
    let visB = await eval(b.handle, "document.visibilityState")
    check("hidden-tab-reports-hidden", visA == "\"hidden\"" && visB == "\"visible\"", "a=\(visA ?? "nil") b=\(visB ?? "nil")")
    let dA = DewEngineBootstrap.diagnostics(a.handle)
    check("hidden-ghost-ordered-out", (dA["ghostWindowVisible"] as? Bool) == false, "\(dA["ghostWindowVisible"] ?? "?")")

    // Tab switch latency (hidden → visible → first frame of the right page).
    var switches: [Double] = []
    for i in 0..<6 {
      let target = i % 2 == 0 ? a : b
      let s0 = Date()
      harness.selectTab(target)
      let ok = await waitPixel(target.handle, x: target === a ? 40 : 600, y: target === a ? 40 : 300, timeout: 3) { target === a ? self.isBlue($0) : self.isGreen($0) }
      if ok != nil { switches.append(Date().timeIntervalSince(s0) * 1000) }
    }
    metrics["core.switchMsMedian"] = median(switches)
    metrics["core.switchMsMax"] = switches.max() ?? -1
    check("tab-switch-renders", switches.count == 6, "switch ms=\(switches.map { Int($0) })")
    let visA2 = await eval(a.handle, "document.visibilityState")
    check("visible-after-switch-back", visA2 == "\"hidden\"" || visA2 == "\"visible\"", "a=\(visA2 ?? "nil")")
    harness.selectTab(a)
    _ = await waitPixel(a.handle, x: 40, y: 40, timeout: 3) { self.isBlue($0) }

    // Resize + move: viewport and ghost frame follow the host view.
    let w = harness.window!
    let orig = w.frame
    w.setFrame(NSRect(x: orig.minX + 40, y: orig.minY + 30, width: orig.width - 200, height: orig.height - 120), display: true)
    let vsize = a.handle.view.bounds.size
    let resized = await evalWait(a.handle, "innerWidth + 'x' + innerHeight", equals: "\"\(Int(vsize.width))x\(Int(vsize.height))\"")
    check("resize-propagates", resized == "\"\(Int(vsize.width))x\(Int(vsize.height))\"", "page=\(resized ?? "nil") view=\(vsize)")
    let d1 = DewEngineBootstrap.diagnostics(a.handle)
    check("ghost-frame-matches-host", (d1["ghostFrame"] as? String) == (d1["hostScreenFrame"] as? String), "ghost=\(d1["ghostFrame"] ?? "") host=\(d1["hostScreenFrame"] ?? "")")
    w.setFrameOrigin(NSPoint(x: orig.minX + 90, y: orig.minY + 60))
    await sleepSeconds(0.2)
    let d2 = DewEngineBootstrap.diagnostics(a.handle)
    check("ghost-follows-window-move", (d2["ghostFrame"] as? String) == (d2["hostScreenFrame"] as? String), "ghost=\(d2["ghostFrame"] ?? "") host=\(d2["hostScreenFrame"] ?? "")")
    w.setFrame(orig, display: true)
    await sleepSeconds(0.3)

    // Move the live page into another window (mini-window) and back, without reload.
    _ = await eval(a.handle, "window.__marker = 'kept'")
    let mini = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    mini.isReleasedWhenClosed = false
    mini.title = "Mini-window"
    mini.makeKeyAndOrderFront(nil)
    a.handle.view.removeFromSuperview()
    a.handle.view.frame = mini.contentView!.bounds
    a.handle.view.autoresizingMask = [.width, .height]
    mini.contentView!.addSubview(a.handle.view)
    a.handle.setVisible(true)
    let miniSize = await evalWait(a.handle, "innerWidth + 'x' + innerHeight", equals: "\"640x480\"")
    let marker = await eval(a.handle, "window.__marker")
    let miniPaint = await waitPixel(a.handle, x: 40, y: 40, timeout: 3) { self.isBlue($0) }
    _ = capture("mini-window", window: mini)
    let d3 = DewEngineBootstrap.diagnostics(a.handle)
    check("mini-window-move-live", miniSize == "\"640x480\"" && marker == "\"kept\"" && miniPaint != nil && (d3["ghostParentIsHost"] as? Bool) == true,
          "size=\(miniSize ?? "nil") marker=\(marker ?? "nil") paintMs=\(miniPaint ?? -1) parentIsHost=\(d3["ghostParentIsHost"] ?? "?") ghostFrame=\(d3["ghostFrame"] ?? "?") hostScreenFrame=\(d3["hostScreenFrame"] ?? "?") wcv=\(d3["wcvFrame"] ?? "?")")
    harness.window.makeKeyAndOrderFront(nil)
    harness.selectTab(b)
    harness.selectTab(a)  // re-embeds a in the main window
    mini.orderOut(nil)
    let backSize = a.handle.view.bounds.size
    let back = await evalWait(a.handle, "innerWidth + 'x' + innerHeight", equals: "\"\(Int(backSize.width))x\(Int(backSize.height))\"")
    let marker2 = await eval(a.handle, "window.__marker")
    check("move-back-without-reload", back == "\"\(Int(backSize.width))x\(Int(backSize.height))\"" && marker2 == "\"kept\"", "size=\(back ?? "nil") marker=\(marker2 ?? "nil")")

    // Cross-site navigation creates a new RenderWidgetHostView: must stay reparented.
    a.handle.load(altFixture("basic.html"))
    _ = await waitUntil(8) { a.handle.state.url?.host() == "localhost" && !a.handle.state.isLoading }
    let crossPaint = await waitPixel(a.handle, x: 40, y: 40, timeout: 5) { self.isBlue($0) }
    let d4 = DewEngineBootstrap.diagnostics(a.handle)
    check("cross-site-stays-reparented", crossPaint != nil && (d4["reparented"] as? Bool) == true && (d4["reattachCount"] as? Int) == 0,
          "paint=\(crossPaint ?? -1) \(d4["reparented"] ?? "") reattach=\(d4["reattachCount"] ?? "")")

    // Renderer crash → isCrashed + delegate; reload recovers in place.
    var crashReason: String?
    harness.onEvent = { ev, _ in if ev.hasPrefix("crash:") { crashReason = ev } }
    noteIntentionalRendererCrash()
    _ = await DewEngineBootstrap.devTools(a.handle, method: "Page.crash", params: nil)
    let crashed = await waitUntil(5) { a.handle.state.isCrashed && crashReason != nil }
    check("crash-reported", crashed, "isCrashed=\(a.handle.state.isCrashed) reason=\(crashReason ?? "nil")")
    a.handle.reload(ignoringCache: false)
    let recovered = await waitUntil(8) { !a.handle.state.isCrashed && !a.handle.state.isLoading }
    let crashPaint = await waitPixel(a.handle, x: 40, y: 40, timeout: 5) { self.isBlue($0) }
    let d5 = DewEngineBootstrap.diagnostics(a.handle)
    check("crash-reload-recovers", recovered && crashPaint != nil && (d5["reparented"] as? Bool) == true, "recovered=\(recovered) paint=\(crashPaint ?? -1)")
    harness.onEvent = nil

    // evaluateJavaScript result types.
    let n = await eval(a.handle, "6*7")
    let s = await eval(a.handle, "'d' + 'ew'")
    let o = await eval(a.handle, "({a:1,b:[true,null]})")
    let u = await eval(a.handle, "undefined")
    let p = await eval(a.handle, "new Promise(r => setTimeout(() => r('later'), 50))")
    let e = await eval(a.handle, "throw new Error('boom')")
    check("evaluate-javascript", n == "42" && s == "\"dew\"" && o == "{\"a\":1,\"b\":[true,null]}" && u == nil && p == "\"later\"" && (e ?? "").contains("boom"),
          "n=\(n ?? "nil") s=\(s ?? "nil") o=\(o ?? "nil") u=\(u ?? "nil") p=\(p ?? "nil") e=\(e ?? "nil")")

    // Focus + typing through the real AppKit path (needs our window key).
    a.handle.load(fixture("basic.html"))
    _ = await waitLoaded(a.handle)
    _ = await waitPixel(a.handle, x: 40, y: 40, timeout: 5) { self.isBlue($0) }
    if inputReady() {
      SyntheticInput.click(at: windowPoint(a.handle, x: 100, y: 135), in: harness.window)
      let editable = await waitUntil(3) { a.handle.state.isEditableFocused }
      SyntheticInput.type("hi", in: harness.window)
      let typed = await evalWait(a.handle, "document.getElementById('log').textContent", equals: "\"hi\"")
      _ = await eval(a.handle, "document.activeElement.blur()")
      let unfocused = await waitUntil(3) { !a.handle.state.isEditableFocused }
      check("click-focus-editable", editable, "isEditableFocused=\(a.handle.state.isEditableFocused)")
      check("typing-reaches-page", typed == "\"hi\"", "log=\(typed ?? "nil")")
      check("blur-clears-editable", unfocused, "")
    } else {
      envBlocked("click-focus-editable", "host window not key (another app frontmost)")
      envBlocked("typing-reaches-page", "host window not key")
    }

    // Load error with a Chromium net code.
    let c = harness.newTab(url: URL(string: "http://127.0.0.1:47931/")!)  // nothing listens there
    let errored = await waitUntil(8) { c.handle.state.lastError != nil }
    check("load-error-net-code", errored && c.handle.state.lastError?.code == -102, "error=\(String(describing: c.handle.state.lastError))")
    c.handle.load(fixture("basic.html"))
    let cleared = await waitUntil(8) { c.handle.state.lastError == nil && !c.handle.state.isLoading && c.handle.state.title == "Basic fixture" }
    check("load-error-clears", cleared, "error=\(String(describing: c.handle.state.lastError))")

    // History.
    c.handle.load(fixture("basic2.html"))
    _ = await waitUntil(8) { c.handle.state.title == "Basic fixture 2" && !c.handle.state.isLoading }
    let hist = await c.handle.navigationHistory()
    c.handle.goBack()
    let wentBack = await waitUntil(5) { c.handle.state.title == "Basic fixture" && c.handle.state.canGoForward }
    c.handle.goToHistoryOffset(1)
    let wentFwd = await waitUntil(5) { c.handle.state.title == "Basic fixture 2" }
    check("history", hist.count >= 3 && wentBack && wentFwd, "entries=\(hist.map { "\($0.offset):\($0.url?.lastPathComponent ?? "")" }) back=\(wentBack) fwd=\(wentFwd)")

    // Zoom, mute.
    let dpr0 = await eval(c.handle, "devicePixelRatio")
    c.handle.setZoomLevel(1.0)
    let zoomed = await waitUntil(3) { c.handle.state.zoomLevel == 1.0 }
    let dpr1 = await eval(c.handle, "devicePixelRatio")
    check("zoom", zoomed && dpr0 != dpr1, "dpr \(dpr0 ?? "nil") -> \(dpr1 ?? "nil") state=\(c.handle.state.zoomLevel)")
    c.handle.setZoomLevel(0)
    c.handle.setAudioMuted(true)
    let muted = await waitUntil(2) { c.handle.state.isMuted }
    check("mute-state", muted, "")
    c.handle.setAudioMuted(false)

    // Favicon.
    let f = harness.newTab(url: fixture("favicon.html"))
    let fav = await waitUntil(8) { f.favicon != nil }
    check("favicon", fav && (f.handle.state.faviconURL?.lastPathComponent == "icon.png"), "url=\(f.handle.state.faviconURL?.absoluteString ?? "nil") image=\(String(describing: f.favicon?.size))")

    // Theme color + page-top color ("Magic" theme inputs).
    f.handle.load(fixture("colors.html"))
    let themed = await waitUntil(6) {
      guard let t = f.handle.state.themeColor, let top = f.handle.state.pageTopColor else { return false }
      return abs(t.r - 1) < 0.02 && abs(t.g - 0) < 0.02 && abs(t.b - 0.4) < 0.02 && top.g > 0.55 && top.r < 0.2
    }
    check("theme-and-top-colors", themed, "theme=\(String(describing: f.handle.state.themeColor)) top=\(String(describing: f.handle.state.pageTopColor))")
    _ = await eval(f.handle, "setTheme('#00ff00')")
    let rethemed = await waitUntil(3) { (f.handle.state.themeColor?.g ?? 0) > 0.95 }
    check("theme-color-live-update", rethemed, "theme=\(String(describing: f.handle.state.themeColor))")
    // E2E theme/none.html shape: no theme-color, #ffcc00 top band on white, loaded after a themed page.
    f.handle.load(fixture("topband.html"))
    let yellow = await waitUntil(8) {
      guard f.handle.state.themeColor == nil, let c = f.handle.state.pageTopColor else { return false }
      return abs(c.r - 1) < 0.06 && abs(c.g - 0.8) < 0.06 && abs(c.b) < 0.06
    }
    _ = capture("topband")
    check("page-top-after-themed-page", yellow, "theme=\(String(describing: f.handle.state.themeColor)) top=\(String(describing: f.handle.state.pageTopColor))")

    // Find in page.
    f.handle.load(fixture("find.html"))
    _ = await waitLoaded(f.handle)
    f.handle.find("dewword", forward: true, matchCase: false, findNext: false)
    let found = await waitUntil(5) { (self.harness.findResults[f.handle.id]?.isFinal ?? false) && self.harness.findResults[f.handle.id]?.matchCount == 25 }
    check("find", found, "result=\(String(describing: harness.findResults[f.handle.id]))")
    let first = harness.findResults[f.handle.id]?.activeMatchOrdinal
    var ordinals: [Int] = []
    for (fwd, expect) in [(true, 2), (true, 3), (false, 2)] {
      harness.findResults[f.handle.id] = nil
      f.handle.find("dewword", forward: fwd, matchCase: false, findNext: true)
      _ = await waitUntil(3) { (self.harness.findResults[f.handle.id]?.isFinal ?? false) }
      ordinals.append(harness.findResults[f.handle.id]?.activeMatchOrdinal ?? -1)
      _ = expect
    }
    check("find-ordinals", first == 1 && ordinals == [2, 3, 2], "first=\(first ?? -1) next,next,prev=\(ordinals)")
    f.handle.stopFinding(clearSelection: true)
    // Rapid title changes: every one reaches the delegate, the last one sticks (visible and background tabs).
    f.handle.load(fixture("title-change.html"))
    let t5 = await waitUntil(5) { f.handle.state.title == "Title 5" }
    let bg = harness.newTab(url: fixture("title-change.html?bg=1"), select: false)
    let bg5 = await waitUntil(10) { bg.handle.state.title == "Title 5" }
    check("title-changes-delivered", t5 && bg5, "visible=\(f.handle.state.title) background=\(bg.handle.state.title)")
    bg.handle.close(force: true)
    // A closed page answers what it's asked at once (an error), never leaves its caller waiting.
    let bgClosed = await waitUntil(5) { DewEngineBootstrap.isClosed(bg.handle) }
    let closedAnswer = SelfTestAnswer()
    Task { @MainActor in closedAnswer.value = await self.eval(bg.handle, "1") ?? "nil" }
    let closedAnswered = await waitUntil(3) { closedAnswer.value != nil }
    check("closed-page-answers", bgClosed && closedAnswered && closedAnswer.value?.hasPrefix("ERROR") == true,
          "closed=\(bgClosed) answer=\(closedAnswer.value ?? "none in 3 s")")
    harness.selectTab(f)
    // Web Audio output (oscillator → destination) sets isAudible like media elements do.
    f.handle.load(fixture("webaudio.html"))
    _ = await waitLoaded(f.handle)
    let osc = await eval(f.handle, "startOsc()", gesture: true)
    let webAudible = await waitUntil(4) { f.handle.state.isAudible }
    _ = await eval(f.handle, "stopOsc()")
    let webSilent = await waitUntil(4) { !f.handle.state.isAudible }
    check("webaudio-audible", webAudible && webSilent, "start=\(osc ?? "nil") audible=\(webAudible) clearedAfterStop=\(webSilent)")
    f.handle.load(fixture("find.html"))
    _ = await waitLoaded(f.handle)
    // Same-document navigations update state.url / title.
    _ = await eval(f.handle, "history.pushState({n: 1}, '', '?pushed=1'); document.title = 'pushed title'; true")
    let pushed = await waitUntil(3) { f.handle.state.url?.query == "pushed=1" && f.handle.state.title == "pushed title" }
    check("pushstate-url-title", pushed, "url=\(f.handle.state.url?.absoluteString ?? "nil") title=\(f.handle.state.title)")

    // HTML fullscreen is presented by the app: ghost never goes fullscreen.
    f.handle.load(fixture("fullscreen.html"))
    _ = await waitLoaded(f.handle)
    let fsr = await eval(f.handle, "goFullscreen()", gesture: true)
    let fsOn = await waitUntil(4) { f.handle.state.isFullscreen }
    let fsElement = await eval(f.handle, "!!document.fullscreenElement")
    let fd = DewEngineBootstrap.diagnostics(f.handle)
    let hostFS = harness.window.styleMask.contains(.fullScreen)
    let fsStateOK = fsOn && fsElement == "true" && !hostFS
    let fsDetail = "req=\(fsr ?? "nil") state=\(f.handle.state.isFullscreen) element=\(fsElement ?? "nil") hostFS=\(hostFS)"
    if TestLaunch.isBackground {
      check("html-fullscreen-state-without-native-space", fsStateOK, fsDetail)
      envBlocked("html-fullscreen-app-driven", "background mode: the ghost window is intentionally on the test desktop, not the active Space")
    } else {
      check("html-fullscreen-app-driven", fsStateOK && (fd["ghostOnActiveSpace"] as? Bool) == true, fsDetail)
    }
    f.handle.exitFullscreen()
    let fsOff = await waitUntil(4) { !f.handle.state.isFullscreen }
    let fsEvents = await evalWait(f.handle, "fsEvents.join(',')", equals: "\"enter,exit\"", timeout: 3)
    check("exit-fullscreen", fsOff && fsEvents == "\"enter,exit\"", "events=\(fsEvents ?? "nil")")

    // Codecs (stock CEF: VP9 only; proprietary-codec build: H.264/AAC too).
    f.handle.load(fixture("codecs.html"))
    _ = await waitLoaded(f.handle)
    let support = await eval(f.handle, "support()")
    let played = await eval(f.handle, "playBoth()")
    notes.append("codecs support=\(support ?? "nil") play=\(played ?? "nil")")
    check("vp9-plays", (played ?? "").contains("\\\"webm\\\":{\\\"t\\\":true"), "play=\(played ?? "nil")")
    metrics["core.h264Plays"] = (played ?? "").contains("\\\"mp4\\\":{\\\"t\\\":true") ? 1 : 0

    let ghostKeysAfter = DewEngineBootstrap.diagnostics(engine)["unintendedGhostKeyCount"] as? Int ?? 0
    check("no-unintended-ghost-key", ghostKeysAfter == ghostKeysBefore, "count=\(ghostKeysAfter)")
  }

  // MARK: popups (M-E2)

  func suitePopups() async {
    let t = harness.newTab(url: fixture("popups.html"))
    _ = await waitLoaded(t.handle)
    let before = harness.childOpens.count

    // Sized cross-origin OAuth popup keeps window.opener, posts back, closes itself.
    let opened = await eval(t.handle, "openAuth()", gesture: true)
    let child = await waitUntil(6) { self.harness.childOpens.count > before }
    let rec = harness.childOpens.last
    check("oauth-popup-opened", opened == "true" && child && rec?.disposition == .newPopup && rec?.features.width == 480,
          "open=\(opened ?? "nil") disp=\(String(describing: rec?.disposition)) w=\(String(describing: rec?.features.width))")
    let token = await evalWait(t.handle, "oauthResult && (oauthResult.token + '|' + oauthResult.sourceIsPopup + '|' + oauthResult.origin)",
                               equals: "\"tok-42|true|\(altFixtures.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))\"", timeout: 8)
    check("oauth-opener-postmessage", (token ?? "").contains("tok-42|true"), "result=\(token ?? "nil")")
    if let c = rec?.child {
      let closed = await waitUntil(6) { self.harness.closedIDs.contains(c.id) }
      check("popup-window-close", closed && harness.requestedCloseIDs.contains(c.id), "closed=\(closed) requested=\(harness.requestedCloseIDs.contains(c.id))")
    }

    // Async window.open (after a timer: no user activation) still works (popup blocker off).
    let before2 = harness.childOpens.count
    _ = await eval(t.handle, "window.oauthResult = null; document.getElementById('asyncopen').click(); true", gesture: true)
    let asyncChild = await waitUntil(6) { self.harness.childOpens.count > before2 }
    let token2 = await evalWait(t.handle, "oauthResult && oauthResult.token", equals: "\"tok-42\"", timeout: 8)
    check("async-window-open", asyncChild && token2 == "\"tok-42\"", "child=\(asyncChild) token=\(token2 ?? "nil")")
    _ = await waitUntil(5) { self.harness.tabs.count == 1 }

    // window.open('') then navigate it.
    let before3 = harness.childOpens.count
    _ = await eval(t.handle, "window.oauthResult = null; openEmpty()", gesture: true)
    let emptyChild = await waitUntil(6) { self.harness.childOpens.count > before3 }
    let token3 = await evalWait(t.handle, "oauthResult && oauthResult.token", equals: "\"tok-42\"", timeout: 8)
    check("empty-window-open-then-navigate", emptyChild && token3 == "\"tok-42\"", "child=\(emptyChild) token=\(token3 ?? "nil")")
    _ = await waitUntil(5) { self.harness.tabs.count == 1 }

    // target=_blank → new foreground tab child (Chrome: noopener by default).
    let before4 = harness.childOpens.count
    _ = await eval(t.handle, "document.getElementById('blank').click(); true", gesture: true)
    let blank = await waitUntil(6) { self.harness.childOpens.count > before4 }
    let brec = harness.childOpens.last
    if let bc = brec?.child { _ = await waitLoaded(bc) }
    check("target-blank-new-tab", blank && brec?.disposition == .newForegroundTab && brec?.child.state.url?.lastPathComponent == "basic2.html",
          "disp=\(String(describing: brec?.disposition)) url=\(brec?.child.state.url?.absoluteString ?? "nil")")
    if let bc = brec?.child {
      let bd = DewEngineBootstrap.diagnostics(bc)
      check("child-reparented", (bd["reparented"] as? Bool) == true, "\(bd["reparented"] ?? "")")
      bc.close(force: true)
    }
    harness.selectTab(t)

    // App blocks the popup → window.open returns null.
    harness.popupDecision = { _, _, _, _ in .block }
    let blocked = await eval(t.handle, "openAuth()", gesture: true)
    check("popup-block-decision", blocked == "false", "open=\(blocked ?? "nil")")
    harness.popupDecision = nil

    // ⌘-click → background tab via OnOpenURLFromTab (no Chrome window).
    if inputReady() {
      let before5 = harness.childOpens.count
      let linkPos = await eval(t.handle, "(() => { const r = document.getElementById('plain').getBoundingClientRect(); return [r.left + 10, r.top + r.height / 2]; })()")
      let nums = (linkPos ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").compactMap { Double($0) }
      if nums.count == 2 {
        SyntheticInput.click(at: windowPoint(t.handle, x: nums[0], y: nums[1]), in: harness.window, modifiers: .command)
      }
      let bg = await waitUntil(6) { self.harness.childOpens.count > before5 }
      check("cmd-click-background-tab", bg && harness.childOpens.last?.disposition == .newBackgroundTab && harness.current === t,
            "disp=\(String(describing: harness.childOpens.last?.disposition))")
    } else {
      envBlocked("cmd-click-background-tab", "host window not key")
    }
    let windows = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 && $0 !== harness.window && !$0.title.isEmpty && $0.title != "Popup" }
    check("no-stray-chrome-windows", windows.isEmpty, "\(windows.map { "\($0.className):\($0.title)" })")
  }

  // MARK: prompts (dialogs, auth, permissions, media capture, external protocols, downloads, menus, keys)

  /// Patch 0053: getDisplayMedia answered with one of Dew's pages (tab capture: no Screen Recording, no macOS prompt), with
  /// its sound; the share reports to the page that runs it, Stop ends its track; preferCurrentTab offers only the page
  /// that asked. A window or a screen needs a click in macOS's picker: a hand check.
  func checkScreenSharePicker(_ t: HarnessTab) async {
    guard DewEngineBootstrap.screenSharePicker else {
      envBlocked("screenshare-page", "no patch 0053 in this engine")
      return
    }
    let shown = harness.newTab(url: fixture("basic2.html"), select: false)
    _ = await waitLoaded(shown.handle)
    var options: ScreenShareOptions?
    harness.mediaHandler = { r in options = r.screenShare; r.share(.page(shown.handle.id), sound: true) }
    let shared = await eval(t.handle, Self.screenShareJS("{video: true, audio: true}"), gesture: true)
    let state = t.handle.state.screenShare
    check("screenshare-page", (shared ?? "").hasPrefix("\"ok:browser:1:") && options?.pageSound == true && options?.thisPageOnly == false
            && state?.kind == .page && state?.sharedPage == shown.handle.id,
          "result=\(shared ?? "nil") options=\(String(describing: options)) state=\(String(describing: state))")
    t.handle.stopScreenShare()
    let ended = await waitUntil(5) { t.handle.state.screenShare == nil }
    let track = await eval(t.handle, "window.__share ? window.__share.getVideoTracks()[0].readyState : 'none'")
    check("screenshare-stop", ended && track == "\"ended\"", "state cleared=\(ended) track=\(track ?? "nil")")
    // Share this page instead keeps the person's sound choice: shared without sound, the page switched to brings none.
    harness.mediaHandler = { r in r.share(.page(shown.handle.id), sound: false) }
    let quiet = await eval(t.handle, Self.screenShareJS("{video: true, audio: true}"), gesture: true)
    let other = harness.newTab(url: fixture("basic.html"), select: false)
    _ = await waitLoaded(other.handle)
    let canSwitch = t.handle.state.screenShare?.canSwitch == true
    t.handle.shareInstead(other.handle.id)
    let switched = await waitUntil(5) { t.handle.state.screenShare?.sharedPage == other.handle.id }
    let afterSwitch = await eval(t.handle, "window.__share.getAudioTracks().length + ':' + window.__share.getVideoTracks()[0].readyState")
    check("screenshare-switch-keeps-sound-off", (quiet ?? "").hasPrefix("\"ok:browser:0:") && canSwitch && switched
            && afterSwitch == "\"0:live\"",
          "result=\(quiet ?? "nil") canSwitch=\(canSwitch) switched=\(switched) after=\(afterSwitch ?? "nil")")
    t.handle.stopScreenShare()
    _ = await waitUntil(5) { t.handle.state.screenShare == nil }
    other.handle.close(force: true)
    // getUserMedia's "desktop" source can't open a capture with the picker on: refused before any card is asked.
    var desktopAsked = false
    harness.mediaHandler = { r in desktopAsked = true; r.respond(allowed: [], remember: false) }
    let desktop = await eval(t.handle, """
      navigator.mediaDevices.getUserMedia({video: {mandatory: {chromeMediaSource: 'desktop'}}})
        .then(s => { s.getTracks().forEach(t => t.stop()); return 'ok'; }, e => 'err:' + e.name)
      """, gesture: true)
    check("screenshare-desktop-gum-refused", !desktopAsked && (desktop ?? "").hasPrefix("\"err:"),
          "result=\(desktop ?? "nil") asked=\(desktopAsked)")
    // preferCurrentTab: only the page that asked.
    options = nil
    harness.mediaHandler = { r in options = r.screenShare; r.share(.page(t.handle.id), sound: false) }
    let current = await eval(t.handle, Self.screenShareJS("{video: true, preferCurrentTab: true}"), gesture: true)
    t.handle.stopScreenShare()
    check("screenshare-this-page", (current ?? "").hasPrefix("\"ok:browser:0:") && options?.thisPageOnly == true,
          "result=\(current ?? "nil") options=\(String(describing: options))")
    // A window's sound is only ever its app's: a page asking windowAudio "system" (Blink's default) gets the app's sound
    // where macOS can give it (15.2: the picker names the window's app), and a silent window where it can't, never the
    // Mac's; "exclude" gets none. The engine answers the pick with what it reports here (patch 0053's
    // DewWindowAudio); the pick itself needs a click in macOS's picker.
    let appSound = ProcessInfo.processInfo.isOperatingSystemAtLeast(
      OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0))
    var windowSound: [String: Bool] = [:]
    for ask in ["system", "window", "exclude"] {
      options = nil
      harness.mediaHandler = { r in options = r.screenShare; r.respond(allowed: [], remember: false) }
      _ = await eval(t.handle, Self.screenShareJS("{video: true, audio: true, windowAudio: '\(ask)'}"), gesture: true)
      windowSound[ask] = options?.windowSound
    }
    check("screenshare-window-sound-is-the-apps",
          windowSound["system"] == appSound && windowSound["window"] == appSound && windowSound["exclude"] == false,
          "windowSound=\(windowSound) macOS 15.2+=\(appSound)")
    // Refused: NotAllowedError, nothing shared.
    harness.mediaHandler = { r in r.respond(allowed: [], remember: false) }
    let refused = await eval(t.handle, Self.screenShareJS("{video: true}"), gesture: true)
    check("screenshare-refused", refused == "\"err:NotAllowedError\"" && t.handle.state.screenShare == nil, "result=\(refused ?? "nil")")
    harness.mediaHandler = nil
    shown.handle.close(force: true)
  }

  /// Shares with `constraints` and waits for a frame: "ok:<displaySurface>:<audio tracks>:<frames>", or "err:<name>".
  static func screenShareJS(_ constraints: String) -> String {
    """
    (async () => {
      try {
        const s = await navigator.mediaDevices.getDisplayMedia(\(constraints));
        window.__share = s;
        const v = s.getVideoTracks()[0];
        const el = document.createElement('video');
        el.muted = true; el.srcObject = s; document.body.appendChild(el);
        await el.play();
        let frames = 0;
        await new Promise(done => {
          const tick = () => { frames++; if (frames >= 2) done(); else el.requestVideoFrameCallback(tick); };
          el.requestVideoFrameCallback(tick);
          setTimeout(done, 5000);
        });
        return 'ok:' + v.getSettings().displaySurface + ':' + s.getAudioTracks().length + ':' + frames;
      } catch (e) { return 'err:' + e.name; }
    })()
    """
  }

  func suitePrompts() async {
    let t = harness.newTab(url: fixture("dialogs.html"))
    _ = await waitLoaded(t.handle)
    var dialogs: [String] = []
    harness.dialogHandler = { r in
      dialogs.append("\(r.kind):\(r.message)")
      switch r.kind {
      case .confirm: r.respond(accept: false, text: nil)
      case .prompt: r.respond(accept: true, text: "Dew")
      default: r.respond(accept: true, text: nil)
      }
      return true
    }
    let a1 = await eval(t.handle, "runAlert()")
    let c1 = await eval(t.handle, "runConfirm()")
    let p1 = await eval(t.handle, "runPrompt()")
    check("js-dialogs", a1 == "true" && c1 == "false" && p1 == "\"Dew\"" && dialogs.count == 3, "alert=\(a1 ?? "nil") confirm=\(c1 ?? "nil") prompt=\(p1 ?? "nil") \(dialogs)")
    _ = await eval(t.handle, "armBeforeUnload()", gesture: true)
    t.handle.load(fixture("basic2.html"))
    let navigated = await waitUntil(6) { t.handle.state.title == "Basic fixture 2" }
    check("beforeunload-routed", navigated && dialogs.contains { $0.hasPrefix("beforeUnload") }, "\(dialogs)")
    harness.dialogHandler = nil

    // HTTP Basic auth.
    var authRealm = ""
    harness.authHandler = { r in authRealm = r.realm; r.respond(username: "dew", password: "secret") }
    t.handle.load(fixture("auth"))
    let authed = await waitUntil(8) { t.handle.state.title == "auth ok" }
    check("http-auth", authed && authRealm == "DewFixture", "title=\(t.handle.state.title) realm=\(authRealm)")
    harness.authHandler = nil

    // Permission prompts (no Chrome bubbles): geolocation denied, notifications allowed.
    t.handle.load(fixture("permissions.html"))
    _ = await waitLoaded(t.handle)
    harness.permissionLog.removeAll()
    // Notifications can't be granted once in Chrome: its prompt offers only "Always allow" (canAllowOnce false).
    var notifOnce: [Bool] = []
    harness.permissionHandler = { r in
      if r.kinds.contains(.notifications) { notifOnce.append(r.canAllowOnce) }
      r.respond(r.kinds.contains(.notifications) ? .allow : .deny, remember: true)
    }
    let geo = await eval(t.handle, "geo()")
    check("geolocation-denied", geo == "\"err:1\"" && harness.permissionLog.contains { $0.contains("geolocation") }, "geo=\(geo ?? "nil") log=\(harness.permissionLog)")
    let notif = await eval(t.handle, "notif()", gesture: true)
    check("notifications-allowed", notif == "\"granted\"" && notifOnce == [false],
          "result=\(notif ?? "nil") canAllowOnce=\(notifOnce) log=\(harness.permissionLog)")
    // With `--system-notifications` (macOS's notifications, off in test launches): sites' banners through
    // UNUserNotificationCenter beside Dew's own (patch 0038).
    notificationDelegateSelectorChecks()
    if harness.options.passthroughSwitches["system-notifications"] != nil { await siteBannerChecks(t) }
    // Chrome's permission page buttons are off (Google Meet's <usermedia>): an Allow through the CEF prompt aborted the app.
    let elements = await eval(t.handle, "['usermedia', 'camera', 'microphone', 'geolocation'].map(n => document.createElement(n).constructor.name).join()")
    check("permission-elements-off", elements == "\"HTMLUnknownElement,HTMLUnknownElement,HTMLUnknownElement,HTMLUnknownElement\"",
          "elements=\(elements ?? "nil")")
    // The "Dew Helper (Alerts)" app (sites' notifications that stay until dismissed) defaults to Alerts and shows as the
    // app in macOS's notification prompt and System Settings: what macOS reads from its bundle.
    let alertsHelper = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/Dew Helper (Alerts).app")
    let alertsInfo = Bundle(url: alertsHelper)?.infoDictionary ?? [:]
    let alertsStyle = alertsInfo["NSUserNotificationAlertStyle"] as? String
    let alertsShownAs = FileManager.default.displayName(atPath: alertsHelper.path)
    let appShownAs = FileManager.default.displayName(atPath: Bundle.main.bundlePath)
    check("notifications-alerts-helper-is-dew-alerts",
          alertsStyle == "alert" && alertsShownAs == appShownAs
            && (alertsInfo["CFBundleIdentifier"] as? String)?.hasSuffix(".helper.alerts") == true,
          "style=\(alertsStyle ?? "nil") shown as=\(alertsShownAs) app shown as=\(appShownAs) id=\(alertsInfo["CFBundleIdentifier"] ?? "nil")")

    // Audio service startup (device enumeration) can be slow on a loaded machine; measure it separately.
    let enumStart = Date()
    let devices = await eval(t.handle, "navigator.mediaDevices.enumerateDevices().then(d => d.map(x => x.kind).join(','))")
    metrics["prompts.enumerateDevicesMs"] = Date().timeIntervalSince(enumStart) * 1000
    notes.append("enumerateDevices=\(devices ?? "nil") in \(Int(metrics["prompts.enumerateDevicesMs"] ?? -1)) ms")
    // getUserMedia via the Dew media-capture request (fake devices in tests); the site starts unanswered.
    forgetMediaPermission(t.handle)
    var asked: [String] = []
    func kindList(_ kinds: Set<MediaCaptureKind>) -> String { kinds.map { "\($0)" }.sorted().joined(separator: "+") }
    harness.mediaHandler = { r in asked.append(kindList(r.kinds)); r.respond(allowed: r.kinds, remember: true) }
    let v0 = Date()
    let videoOnly = await eval(t.handle, "cam(true, false)", gesture: true)
    notes.append("gUM video-only=\(videoOnly ?? "nil") in \(Int(Date().timeIntervalSince(v0) * 1000)) ms")
    _ = await eval(t.handle, "stopCam()")
    let a0 = Date()
    let audioOnly = await eval(t.handle, "cam(false, true)", gesture: true)
    notes.append("gUM audio-only=\(audioOnly ?? "nil") in \(Int(Date().timeIntervalSince(a0) * 1000)) ms")
    _ = await eval(t.handle, "stopCam()")
    let cam = await eval(t.handle, "cam(true, true)", gesture: true)
    let capturing = await waitUntil(4) { t.handle.state.isCapturingCamera && t.handle.state.isCapturingMicrophone }
    micCheck("getusermedia-allowed", cam == "\"ok:audio,video\"", "result=\(cam ?? "nil") log=\(harness.permissionLog)")
    micCheck("capture-state", capturing, "camera=\(t.handle.state.isCapturingCamera) mic=\(t.handle.state.isCapturingMicrophone)")
    _ = await eval(t.handle, "stopCam()")
    // An Allow with "Remember for this site" is the site's: the camera + microphone request after the two single ones is
    // answered without asking.
    micCheck("getusermedia-allowed-asks-once", asked == ["camera", "microphone"], "prompts=\(asked)")
    // Chrome knows it too (Meet's flow, "Mic not found" without): with the stream stopped, the page lists each device
    // with an id and gets those exact devices without a prompt; navigator.permissions says granted.
    asked = []
    let meet = await eval(t.handle, Self.meetDeviceFlowJS, gesture: true)
    micCheck("getusermedia-site-permission", meet == "\"granted,granted,1,1,ok:audio,video\"" && asked.isEmpty,
             "camera,microphone,camera ids,microphone ids,exact-device getUserMedia = \(meet ?? "nil"); prompts=\(asked)")
    // …also back on the site after another one.
    for site in [altFixtures, fixtures] {
      t.handle.load(URL(string: "permissions.html", relativeTo: site)!.absoluteURL)
      _ = await evalWait(t.handle, "location.host + ':' + (typeof cam)", equals: "\"\(site.host() ?? ""):\(site.port ?? 0):function\"", timeout: 8)
    }
    let back = await eval(t.handle, "cam(true, true)", gesture: true)
    micCheck("getusermedia-allowed-stays", back == "\"ok:audio,video\"" && asked.isEmpty, "result=\(back ?? "nil") prompts=\(asked)")
    _ = await eval(t.handle, "stopCam()")
    // Website settings write a site's https origins; the answer here is on http and a port: they reach it too.
    if let host = fixtures.host(), let https = URL(string: "https://\(host)") {
      engine.setContentSetting(.camera, origin: https, value: .block, profile: t.handle.profile)
      let never = await eval(t.handle, Self.mediaPermissionStateJS)
      engine.setContentSetting(.camera, origin: https, value: .default, profile: t.handle.profile)
      let reset = await eval(t.handle, Self.mediaPermissionStateJS)
      check("getusermedia-site-settings-reach-answer", (never ?? "").hasPrefix("\"denied,") && (reset ?? "").hasPrefix("\"prompt,"),
            "Never → \(never ?? "nil"), then Ask → \(reset ?? "nil")")
    }
    // …and an origin set itself (Website settings opened on an http page), without any prompt there.
    let alt = altFixtures
    t.handle.load(URL(string: "permissions.html", relativeTo: alt)!.absoluteURL)
    _ = await evalWait(t.handle, "location.host + ':' + (typeof cam)", equals: "\"\(alt.host() ?? ""):\(alt.port ?? 0):function\"", timeout: 8)
    if let altHost = alt.host(), let altSite = mediaSite(t.handle), let altHTTPS = URL(string: "https://\(altHost)") {
      engine.setContentSetting(.camera, origin: altSite, value: .allow, profile: t.handle.profile)
      let allowed = await eval(t.handle, Self.mediaPermissionStateJS)
      engine.setContentSetting(.camera, origin: altHTTPS, value: .block, profile: t.handle.profile)
      let blocked = await eval(t.handle, Self.mediaPermissionStateJS)
      engine.setContentSetting(.camera, origin: altHTTPS, value: .default, profile: t.handle.profile)
      check("getusermedia-site-settings-reach-set-origin", (allowed ?? "").hasPrefix("\"granted,") && (blocked ?? "").hasPrefix("\"denied,"),
            "Allow on \(altSite) → \(allowed ?? "nil"), then Never on \(altHTTPS) → \(blocked ?? "nil")")
    }
    t.handle.load(fixture("permissions.html"))
    _ = await evalWait(t.handle, "location.host + ':' + (typeof cam)",
                       equals: "\"\(fixtures.host() ?? ""):\(fixtures.port ?? 0):function\"", timeout: 8)
    // A frame asking inside the page: the prompt names the page's site, which the answer is for (as in Chrome).
    forgetMediaPermission(t.handle)
    var askedBy: [String] = []
    harness.mediaHandler = { r in askedBy.append(r.origin?.host() ?? "nil"); r.respond(allowed: [], remember: false) }
    let framed = await eval(t.handle, Self.framedCameraJS(altFixture("permissions.html")), gesture: true)
    check("getusermedia-frame-names-page", askedBy == [fixtures.host() ?? ""] && framed == "\"err:NotAllowedError\"",
          "prompt for \(askedBy), frame result=\(framed ?? "nil")")
    // Mixed: the camera is the site's already, only the microphone is asked; "Don't allow" + remember blocks just it.
    harness.mediaHandler = { r in r.respond(allowed: r.kinds, remember: true) }
    _ = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    asked = []
    harness.mediaHandler = { r in asked.append(kindList(r.kinds)); r.respond(allowed: [], remember: true) }
    let mixed = await eval(t.handle, "cam(true, true)", gesture: true)
    let mixedState = await eval(t.handle, Self.mediaPermissionStateJS)
    check("getusermedia-asks-only-undecided", mixed == "\"err:NotAllowedError\"" && asked == ["microphone"]
          && (mixedState ?? "").hasPrefix("\"granted,denied,"), "result=\(mixed ?? "nil") prompts=\(asked) state=\(mixedState ?? "nil")")
    // "Don't allow": refused, nothing kept, asked again next time.
    forgetMediaPermission(t.handle)
    asked = []
    harness.mediaHandler = { r in asked.append(kindList(r.kinds)); r.respond(allowed: [], remember: false) }
    let denied = await eval(t.handle, "cam(true, false)", gesture: true)
    let deniedState = await eval(t.handle, Self.mediaPermissionStateJS)
    check("getusermedia-denied", denied == "\"err:NotAllowedError\"" && asked == ["camera"] && deniedState == "\"prompt,prompt,0,0\"",
          "result=\(denied ?? "nil") prompts=\(asked) state=\(deniedState ?? "nil")")
    // "Don't allow" with "Remember for this site": refused without asking, until the site's setting changes.
    harness.mediaHandler = { r in asked.append(kindList(r.kinds)); r.respond(allowed: [], remember: true) }
    _ = await eval(t.handle, "cam(true, false)", gesture: true)
    asked = []
    let blocked = await eval(t.handle, "cam(true, false)", gesture: true)
    check("getusermedia-blocked-remembered", blocked == "\"err:NotAllowedError\"" && asked.isEmpty, "result=\(blocked ?? "nil") prompts=\(asked)")
    // A late Allow (macOS asked first) loses to a newer decision: the site was blocked while the prompt was up.
    forgetMediaPermission(t.handle)
    harness.mediaHandler = { [self] r in
      if let site = mediaSite(t.handle) { engine.setContentSetting(.camera, origin: site, value: .block, profile: t.handle.profile) }
      r.respond(allowed: r.kinds, remember: false)
    }
    let late = await eval(t.handle, "cam(true, false)", gesture: true)
    let lateState = await eval(t.handle, Self.mediaPermissionStateJS)
    check("getusermedia-late-answer-loses", late == "\"err:NotAllowedError\"" && (lateState ?? "").hasPrefix("\"denied,"),
          "result=\(late ?? "nil") state=\(lateState ?? "nil")")
    // …and to a Website settings change made while macOS was asking (the answer waits 0.6 s here), even one that leaves
    // the value as it was — in the same profile only.
    DewEngineBootstrap.fakeDeviceAnswerDelay = 0.6
    func changeWhileAsking(_ profile: ProfileKind) -> (any MediaCaptureRequest) -> Void {
      { [self] r in
        r.respond(allowed: r.kinds, remember: false)
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: 200_000_000)
          if let site = mediaSite(t.handle) { engine.setContentSetting(.camera, origin: site, value: .default, profile: profile) }
        }
      }
    }
    forgetMediaPermission(t.handle)
    harness.mediaHandler = changeWhileAsking(t.handle.profile)
    let edited = await eval(t.handle, "cam(true, false)", gesture: true)
    forgetMediaPermission(t.handle)
    harness.mediaHandler = changeWhileAsking(.incognito(id: "selftest-elsewhere"))
    let elsewhere = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    DewEngineBootstrap.fakeDeviceAnswerDelay = 0
    check("getusermedia-late-answer-loses-to-edit", edited == "\"err:NotAllowedError\"" && elsewhere == "\"ok:video\"",
          "edited here → \(edited ?? "nil"); edited in another profile → \(elsewhere ?? "nil")")
    await checkAllowOnce(t)
    await checkLocationAsksMacOS(t)
    forgetMediaPermission(t.handle)
    var screenKinds: Set<MediaCaptureKind> = []
    harness.mediaHandler = { r in screenKinds = r.kinds; r.respond(allowed: r.kinds, remember: false) }
    // With the screen share picker (patch 0053) an Allow opens macOS's picker, which needs a click: the shares are checked
    // by `checkScreenSharePicker` with a page instead.
    let screen: String? = DewEngineBootstrap.screenSharePicker ? nil : await eval(t.handle, "screen()", gesture: true)
    let hasTCC = CGPreflightScreenCaptureAccess()
    if DewEngineBootstrap.screenSharePicker {
      envBlocked("getdisplaymedia", "patch 0053: a screen is picked in macOS's picker (a click); pages are shared in screenshare-*")
    } else if hasTCC {
      check("getdisplaymedia", screen == "\"ok:1\"" && screenKinds.contains(.screenVideo), "result=\(screen ?? "nil") kinds=\(screenKinds)")
    } else {
      // Without macOS Screen Recording permission the request flow is still ours; capture itself fails.
      check("getdisplaymedia-request-flow", screenKinds.contains(.screenVideo), "kinds=\(screenKinds) result=\(screen ?? "nil") (no Screen Recording TCC: manual check needed)")
    }
    harness.mediaHandler = nil
    await checkScreenSharePicker(t)
    harness.permissionHandler = nil

    // External protocol → app prompt (never Chrome's dialog), app declines.
    var external: URL?
    harness.externalHandler = { r in external = r.url; r.respond(open: false, remember: false) }
    _ = await eval(t.handle, "location.href = 'mailto:owner@example.com'; true", gesture: true)
    let ext = await waitUntil(4) { external != nil }
    check("external-protocol-routed", ext && external?.scheme == "mailto", "url=\(external?.absoluteString ?? "nil")")
    harness.externalHandler = nil

    // Navigation policy: the app cancels a navigation.
    harness.navigationDecision = { r in r.url.lastPathComponent == "basic2.html" && r.isMainFrame ? .cancel : .allow }
    t.handle.load(fixture("basic.html"))
    _ = await waitLoaded(t.handle)
    _ = await eval(t.handle, "document.getElementById('link').click(); true", gesture: true)
    await sleepSeconds(1.0)
    check("navigation-policy-cancel", t.handle.state.url?.lastPathComponent == "basic.html", "url=\(t.handle.state.url?.absoluteString ?? "nil")")
    harness.navigationDecision = nil

    // Downloads: no dialog, delegate destination, "name (1).ext" de-dup, completion.
    let dir = output.appendingPathComponent("downloads", isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    harness.downloadDirectory = dir
    harness.downloadEvents.removeAll()
    // A second download without a new gesture triggers Chrome's "multiple downloads" permission → app allows.
    harness.permissionHandler = { r in r.respond(r.kinds.contains(.multipleDownloads) ? .allow : .deny, remember: false) }
    t.handle.load(fixture("downloads.html"))
    _ = await waitLoaded(t.handle)
    // Chrome's download UI (patch 0008 keeps it off screen): the bubble opens once downloads finish and closes itself
    // after 5 s, a "download started" animation flies to the hidden toolbar; never seen while the app is inactive.
    // Every Chromium widget window that shows up from the first download until 6 s after the last one counts.
    let visibleWidgets = { NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidgetMacNSWindow") } }
    let widgetsBefore = Set(visibleWidgets().map(ObjectIdentifier.init))
    let activeForBubble = inputReady()
    let watch = WidgetWatch()
    let watcher = Task { @MainActor in
      while !Task.isCancelled {
        for w in visibleWidgets() where !widgetsBefore.contains(ObjectIdentifier(w)) {
          watch.seen[ObjectIdentifier(w)] = "\(w.className) \(w.frame)"
        }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
    for i in 0..<2 {
      _ = await eval(t.handle, "document.getElementById('attach').click(); true", gesture: true)
      _ = await waitUntil(10) { self.harness.downloadEvents.filter { $0.hasPrefix("complete") }.count >= i + 1 }
    }
    let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    let item = harness.downloads.values.first
    check("downloads", files.contains("dew-fixture.txt") && files.contains("dew-fixture (1).txt"),
          "files=\(files) events=\(harness.downloadEvents) mime=\(item?.mimeType ?? "") origin=\(String(describing: item?.originatingBrowser))")
    check("download-originating-browser", item?.originatingBrowser == t.handle.id, "\(String(describing: item?.originatingBrowser)) vs \(t.handle.id)")
    _ = await waitUntil(6) { !watch.seen.isEmpty }
    watcher.cancel()
    if !noDownloadUIPatchApplied {
      envBlocked("download-no-chrome-bubble", "CEF without patch 0008 (Chrome's download bubble is the fallback there)")
    } else if !activeForBubble || !inputReady() {
      envBlocked("download-no-chrome-bubble", "host window not key")
    } else {
      check("download-no-chrome-bubble", watch.seen.isEmpty, "visible=\(watch.seen.values.sorted())")
    }
    // A download Safe Browsing flags (its hash is on the manual blocklist, EngineWiring): Chrome holds it until it's
    // kept or deleted, and patch 0007 tells the engine. Kept: saved; deleted: gone; kept after the page that started it
    // closed (CEF stops reporting then): Chrome still finds and keeps it; flagged only after its page closed: the
    // engine reads the verdict and the end itself.
    if downloadDangerPatchApplied {
      var outcomes: [String] = []
      for (n, (keep, closeFirst)) in [(true, false), (false, false), (true, true)].enumerated() {
        let flaggedName = "dew-flagged-\(n).command"
        // A tab each: Chrome limits automatic downloads per tab.
        let tab = await openTab(fixture("downloads.html"), select: false)
        defer { tab.handle.close(force: true) }
        let known = Set(harness.downloads.keys)
        _ = await eval(tab.handle, """
          const a = document.createElement('a');
          a.href = '/download?name=\(flaggedName)&size=\(FixtureServer.flaggedDownloadSize)';
          document.body.append(a); a.click(); a.remove(); true
          """, gesture: true)
        var flagged: (any DownloadItem)?
        _ = await waitUntil(15) {
          flagged = self.harness.downloads.first { !known.contains($0.key) && $0.value.danger != .none }?.value
          return flagged != nil
        }
        guard let item = flagged else {
          // Why Safe Browsing's download check finished (DownloadCheckResultReason, e.g. 13 = ping disabled).
          let (stats, _) = await DewEngineBootstrap.devTools(tab.handle, method: "Browser.getHistogram",
                                                                params: "{\"name\":\"SBClientDownload.CheckDownloadStats\"}")
          outcomes.append("not flagged: \(harness.downloads.values.filter { !known.contains($0.id) }.map { "\($0.suggestedFilename) \($0.state) \($0.danger)" }) check reasons: \(stats ?? "none")")
          break
        }
        let held = item.danger == .dangerous && item.state == .inProgress
        if closeFirst {
          tab.handle.close(force: true)
          _ = await waitUntil(3) { false }
          let kept = item.keepDangerous()
          // CEF no longer reports it: the engine's poll must report its completion, once.
          _ = await waitUntil(10) { item.state == .completed }
          let completions = harness.downloadEvents.filter { $0 == "complete \(flaggedName)" }.count
          let saved = item.destination.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
          let ok = held && kept && item.state == .completed && completions == 1 && saved
          outcomes.append("keep after the page closed \(ok ? "ok" : "FAIL") held=\(held) kept=\(kept) state=\(item.state) completions=\(completions) saved=\(saved)")
          continue
        }
        if keep { item.keepDangerous() } else { item.cancel() }
        _ = await waitUntil(10) { keep ? item.state == .completed : item.state == .cancelled }
        let saved = item.destination.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let ok = held && item.danger == .none && (keep ? item.state == .completed && saved : item.state == .cancelled && !saved)
        outcomes.append("\(keep ? "keep" : "delete") \(ok ? "ok" : "FAIL") held=\(held) state=\(item.state) danger=\(item.danger) saved=\(saved)")
      }
      // The page closes while the download is still receiving data: as in Chrome, the download goes on and is saved
      // whole (it couldn't have been flagged yet), and the engine reports its completion itself, once, since CEF stops
      // reporting with the page gone.
      do {
        let tab = await openTab(fixture("downloads.html"), select: false)
        let known = Set(harness.downloads.keys)
        _ = await eval(tab.handle, """
          const a = document.createElement('a');
          a.href = '/download?name=dew-held.bin&size=5000&hold=1500';
          document.body.append(a); a.click(); a.remove(); true
          """, gesture: true)
        var started: (any DownloadItem)?
        _ = await waitUntil(10) {
          started = self.harness.downloads.first { !known.contains($0.key) }?.value
          return started != nil
        }
        // The fixture holds the second half of the body for 1.5 s: the page must close before it arrives.
        let midway = started.map { $0.state == .inProgress && $0.receivedBytes < 5000 } ?? false
        tab.handle.close(force: true)
        if let item = started {
          _ = await waitUntil(8) { item.state != .inProgress && item.state != .paused }
          let completions = harness.downloadEvents.filter { $0 == "complete dew-held.bin" }.count
          let size = item.destination.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int }
          let ok = midway && item.state == .completed && item.danger == .none && completions == 1 && size == 5000
          outcomes.append("page closed mid-download \(ok ? "ok" : "FAIL") midway=\(midway) state=\(item.state) completions=\(completions) size=\(size.map(String.init) ?? "none")")
        } else {
          outcomes.append("page closed mid-download FAIL: no download")
        }
      }
      // A flagged download in a private page whose page closes: its private profile goes with the page (and Chrome
      // deletes its downloads), so the engine reports it ended instead of polling it forever.
      do {
        let tab = harness.newTab(url: fixture("downloads.html"), profile: .incognito(id: UUID().uuidString), select: false)
        _ = await waitLoaded(tab.handle)
        let known = Set(harness.downloads.keys)
        _ = await eval(tab.handle, """
          const a = document.createElement('a');
          a.href = '/download?name=dew-flagged-private.command&size=\(FixtureServer.flaggedDownloadSize)';
          document.body.append(a); a.click(); a.remove(); true
          """, gesture: true)
        var flagged: (any DownloadItem)?
        _ = await waitUntil(15) {
          flagged = self.harness.downloads.first { !known.contains($0.key) && $0.value.danger != .none }?.value
          return flagged != nil
        }
        tab.handle.close(force: true)
        if let item = flagged {
          _ = await waitUntil(10) { item.state != .inProgress }
          let ended = harness.downloadEvents.contains("canceled dew-flagged-private.command")
          let ok = item.state == .cancelled && item.danger == .none && ended && !item.keepDangerous()
          outcomes.append("private page closed while flagged \(ok ? "ok" : "FAIL") state=\(item.state) danger=\(item.danger) reported=\(ended)")
        } else {
          outcomes.append("private page closed while flagged FAIL: not flagged")
        }
      }
      check("download-flagged-keep-delete", outcomes.count == 5 && outcomes.allSatisfy { $0.contains(" ok ") }, outcomes.joined(separator: "; "))
    } else {
      envBlocked("download-flagged-keep-delete", "CEF without patch 0007")
    }
    harness.permissionHandler = nil

    // Context menu: app actions appended, Chrome's "open in new tab/window" items removed, selection routed.
    harness.contextActions = [ContextMenuAction(id: "dew.test", title: "Dew Test Action")]
    t.handle.load(fixture("basic.html"))
    _ = await waitLoaded(t.handle)
    _ = await waitPixel(t.handle, x: 40, y: 40, timeout: 5) { self.isBlue($0) }
    DewEngineBootstrap.testAutoSelectNextContextMenu(t.handle, title: "Dew Test Action")
    let linkPoint = windowPoint(t.handle, x: 30, y: 190)
    let linkRect = await eval(t.handle, "(() => { const r = document.getElementById('link').getBoundingClientRect(); return [r.left + 5, r.top + r.height / 2]; })()")
    let lp = (linkRect ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").compactMap { Double($0) }
    let point = lp.count == 2 ? windowPoint(t.handle, x: lp[0], y: lp[1]) : linkPoint
    SyntheticInput.mouse(.rightMouseDown, at: point, in: harness.window)
    SyntheticInput.mouse(.rightMouseUp, at: point, in: harness.window)
    let selected = await waitUntil(4) { self.harness.log.contains { $0.contains("contextAction dew.test") } }
    let menu = DewEngineBootstrap.diagnostics(t.handle)["lastContextMenu"] as? [String] ?? []
    check("context-menu-app-action", selected, "menu=\(menu)")
    check("context-menu-no-chrome-tab-items", !menu.contains { $0.localizedCaseInsensitiveContains("new tab") || $0.localizedCaseInsensitiveContains("new window") || $0.localizedCaseInsensitiveContains("incognito") },
          "menu=\(menu)")
    harness.contextActions = []

    // Keyboard: pre-dispatch shortcut swallowed (incl. its key-up), other keys reach the page.
    t.handle.load(fixture("focus.html"))
    _ = await waitLoaded(t.handle)
    if inputReady() {
      var pre: [String] = []
      var post: [String] = []
      harness.keyHandler = { e, isPre in
        if isPre { pre.append(e.charactersIgnoringModifiers ?? "") } else { post.append(e.charactersIgnoringModifiers ?? "") }
        return isPre && e.charactersIgnoringModifiers == "k"
      }
      t.handle.focusContent()
      await sleepSeconds(0.2)
      SyntheticInput.key("k", keyCode: 40, in: harness.window)
      SyntheticInput.key("j", keyCode: 38, in: harness.window)
      let keys = await evalWait(t.handle, "keys.join(',')", equals: "\"down:j,up:j\"")
      check("key-predispatch-swallow", keys == "\"down:j,up:j\"" && pre.contains("k"), "page=\(keys ?? "nil") pre=\(pre) post=\(post)")
      check("key-unhandled-delivered", post.contains("j"), "post=\(post)")
      harness.keyHandler = nil
    } else {
      envBlocked("key-predispatch-swallow", "host window not key")
    }

    await chromiumUIOffChecks()
  }

  /// Chromium's own UI a person would have to answer stays off. The switches are on the browser's command line.
  /// FedCM is an exception, with Chromium patch 0055: its core prompts are on, every FedCM feature beyond them is named
  /// off; without the patch pages see no FedCM (no account chooser can open). The `fedcm` suite tests its UI. Chrome's
  /// save-password bubble shows in a scratch profile where the test turns it back on (the positive control) and not in
  /// the shared one. Printing is Chrome's print preview (an allowed exception), held while the page that asks isn't
  /// shown. The prefs per profile are checked in `profiles`.
  func chromiumUIOffChecks() async {
    let disabled = DewEngineBootstrap.chromiumSwitch("disable-features") ?? ""
    let blinkDisabled = DewEngineBootstrap.chromiumSwitch("disable-blink-features") ?? ""
    let silentDebugger = DewEngineBootstrap.chromiumSwitch("silent-debugger-extension-api")
    let disabledNames = Set(disabled.split(separator: ",").map(String.init))
    let blinkDisabledNames = Set(blinkDisabled.split(separator: ",").map(String.init))
    let fedcmOn = engine.supportsSignInPrompts
    // With FedCM on, the extras stay named off (the omnibox chip, the ambient bubble, IdP registration, autofill…).
    let fedcmExtras: Set<String> = ["FedCmAmbientUI", "FedCmAmbientBubble", "FedCmIdPRegistration", "FedCmDelegation", "FedCmAutofill",
                                    "FedCmLightweightMode", "FedCmEmbedderInitiatedLogin", "SegmentationPlatformFedCmUser"]
    let fedcmSwitches = fedcmOn
      ? !disabledNames.contains("FedCm") && !blinkDisabledNames.contains("FedCm") && disabledNames.isSuperset(of: fedcmExtras)
        && blinkDisabledNames.contains("FedCmIdPRegistration")
      : disabledNames.contains("FedCm") && blinkDisabledNames.contains("FedCm")
    check("chromium-ui-switches", silentDebugger != nil && fedcmSwitches,
          "fedcm=\(fedcmOn ? "on" : "off") silent-debugger-extension-api=\(silentDebugger != nil) disable-features=\(disabled) "
            + "disable-blink-features=\(blinkDisabled)")
    // CEF's own --disable-features stay: Dew adds its list after CEF's instead of replacing it (156 and 158 both turn off
    // LensOverlay and AutofillActorMode; on 158 a replaced list turned AperitifHelpers back on and no page loaded).
    // KillOnInvalidNavigationHeaders, which CEF also turns off, stays on in Dew (DewEngineCore.mm).
    // Each of CEF's own entries (whatever this engine's CEF turns off) must still be on the final list.
    func names(_ list: String) -> Set<String> {
      Set(list.split(separator: ",").map { entry -> String in
        var name = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("*") { name.removeFirst() }
        // Trimmed again after the cut, as dew::FeatureListEntryName does ("Name :p" names "Name").
        return String(name.prefix { $0 != ":" && $0 != "<" }).trimmingCharacters(in: .whitespacesAndNewlines)
      }.filter { !$0.isEmpty })
    }
    let features = names(disabled)
    let cefOwn = names(DewEngineBootstrap.cefOwnDisabledFeatures).subtracting(["KillOnInvalidNavigationHeaders"])
    // An empty CEF list fails on purpose: CEF 156 and 158 both write theirs before Dew's hook, so empty means the capture
    // in OnBeforeCommandLineProcessing stopped working. An engine whose CEF writes none would need this check changed.
    check("cef-disabled-features-kept",
          !cefOwn.isEmpty && features.isSuperset(of: cefOwn) && !features.contains("KillOnInvalidNavigationHeaders"),
          "cef=\(DewEngineBootstrap.cefOwnDisabledFeatures) disable-features=\(disabled)")
    // Google-only calls: AI Mode's eligibility check (www.google.com/async/folae), the search preconnect and the network
    // time check (clients2.google.com/time) are off, on the list Chromium uses (the last --disable-features).
    let googleOff = ["AimEnabled", "PreconnectToSearch", "NetworkTimeServiceQuerying"]
    check("google-features-off", features.isSuperset(of: googleOff),
          "missing=\(googleOff.filter { !features.contains($0) }) disable-features=\(disabled)")
    // Chromium never asks accounts.google.com/ListAccounts which Google accounts the cookie jar holds: the switch
    // is on its command line, and the framework has patch 0020, without which the switch does nothing.
    if !noListAccountsPatchApplied {
      envBlocked("google-list-accounts-off", "CEF without patch 0020 (the switch does nothing there; ListAccounts goes out)")
    } else {
      let listAccountsSwitch = DewEngineBootstrap.chromiumSwitch("no-gaia-list-accounts")
      check("google-list-accounts-off", listAccountsSwitch != nil, "no-gaia-list-accounts=\(listAccountsSwitch != nil)")
    }
    await pdfSaveToDriveChecks()
    // Extension update checks carry no usage data (roll call, active days, install dates, hardware details): the
    // switch is on its command line, and the framework has patch 0079, without which the switch does nothing.
    if !stripExtensionUpdateDataPatchApplied {
      envBlocked("extension-update-data-stripped", "CEF without patch 0079 (the switch does nothing there)")
    } else {
      let stripSwitch = DewEngineBootstrap.chromiumSwitch("dew-strip-extension-update-data")
      check("extension-update-data-stripped", stripSwitch != nil, "dew-strip-extension-update-data=\(stripSwitch != nil)")
    }

    // Certificate Transparency is enforced (Chromium does that only in Google Chrome builds).
    let enabledNames = names(DewEngineBootstrap.chromiumSwitch("enable-features") ?? "")
    check("certificate-transparency-on", enabledNames.contains("CertificateTransparencyAskBeforeEnabling") &&
            !features.contains("CertificateTransparencyAskBeforeEnabling"),
          "enable-features=\(DewEngineBootstrap.chromiumSwitch("enable-features") ?? "")")

    // HTTPS-First never shows Chrome's own "Continue to site / Go back" dialog (a window of Chrome's, outside Dew's): with
    // patch 0103 the block asks Dew, which shows its own warning; without it, the dialog is off and the block is Dew's
    // error card.
    let httpsFirstAsksDew = DewEngineCore.httpsFirstAsksEmbedderSupported()
    check("https-first-dialog-dews", httpsFirstAsksDew != features.contains("HttpsFirstDialogUi"),
          "patch 0103=\(httpsFirstAsksDew) disable-features=\(disabled)")

    let t = await openTab(fixture("chromium-ui.html"))
    // Speech recognition isn't in pages (it sends the microphone to Google's speech service); speech synthesis stays.
    let speech = await eval(t.handle, "[typeof webkitSpeechRecognition, typeof SpeechRecognition, typeof speechSynthesis].join(',')") ?? "nil"
    check("speech-recognition-off", speech == "\"undefined,undefined,object\"", "speech=\(speech) disable-blink-features=\(blinkDisabled)")
    let api = await eval(t.handle, "[typeof IdentityCredential, typeof IdentityProvider, typeof navigator.login, "
                         + "typeof (window.IdentityProvider && IdentityProvider.register)].join(',')") ?? "nil"
    // Without FedCM the identity member is unknown and the request ends at once; with it, the config (missing here)
    // fails the request without a dialog. IdP registration stays off either way.
    // With FedCM on, Chromium delays a failed request's rejection on purpose (so a site can't time the IdP's answers);
    // the DevTools FedCm domain turns that off for the test.
    if fedcmOn { _ = try? await t.handle.devToolsMethod("FedCm.enable", params: ["disableRejectionDelay": true]) }
    _ = await eval(t.handle, "window.fedcmResult = 'pending'; runFedCm(); true", gesture: true)
    let fedcm = await evalWait(t.handle, "window.fedcmResult !== 'pending'", equals: "true", timeout: 15) == "true"
    let fedcmResult = await eval(t.handle, "window.fedcmResult") ?? "nil"
    check(fedcmOn ? "fedcm-api" : "fedcm-off",
          api == (fedcmOn ? "\"function,function,object,undefined\"" : "\"undefined,undefined,undefined,undefined\"") && fedcm,
          "api=\(api) result=\(fedcmResult)")

    // Before the print checks: a print preview left waiting in a localhost page holds that site's renderer, where the
    // passkey fixture runs (measured: its first evals waited 3 minutes once).
    await passkeyChecks()
    await chromeBubbleChecks()
    await printChecks(t)
    t.handle.close(force: true)
  }

  /// Chromium's PDF viewer offers no Save to Drive. Its flow asks Chromium's own Google sign-in for an account, which a Dew
  /// profile never has, so it opens Chromium's add-account pop-up; Dew opens that address as its own page instead, and
  /// the account chooser crashed the app with no pop-up back. Read from the viewer itself (its extension frame), once its
  /// strings (which carry the flag) and its document have both arrived, so a viewer still starting up can't pass. The
  /// window is captured with the viewer's toolbar for the record.
  func pdfSaveToDriveChecks() async {
    let t = await openTab(fixture("document.pdf"))
    defer { t.handle.close(force: true) }
    let frames = DevToolsSessionClient()
    defer { frames.close() }
    do {
      try await frames.open(on: t.handle)
    } catch {
      check("pdf-save-to-drive-off", false, "no DevTools session on the PDF's page: \(error)")
      return
    }
    let viewer = "chrome-extension://mhjfbmdgcfjbbpaeojofohoefgiehjai/"
    let js = "(() => { const v = document.querySelector('pdf-viewer'); "
      + "return v && v.strings && v.docLength_ > 0 ? String(v.pdfSaveToDriveEnabled_) : 'loading'; })()"
    var state = "no viewer frame"
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
      if let frame = frames.attached.first(where: { $0.url.hasPrefix(viewer) }) {
        let result = try? await frames.call("Runtime.evaluate", ["expression": js, "returnByValue": true], target: frame.session)
        state = (result?["result"] as? [String: Any])?["value"] as? String ?? "no answer"
        if state == "true" || state == "false" { break }
      }
      await sleepSeconds(0.25)
    }
    check("pdf-save-to-drive-off", state == "false", "save to drive=\(state) frames=\(frames.attached.map(\.url))")
    await sleepSeconds(1)
    _ = capture("pdf-viewer")
  }

  // MARK: No Chromium passkey UI

  /// The value a page expression gives, decoded (`eval` returns it as JSON).
  func evalValue(_ h: any BrowserHandle, _ js: String, gesture: Bool = false) async -> Any? {
    guard let text = await eval(h, js, gesture: gesture), let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
  }

  /// The flows the app lets through to Chromium's own passkey UI (DEW_ENGINE_CHROMIUM_PASSKEYS, read by the renderer
  /// helper too): empty in the app. Set, the passkey checks are the positive control: what Chromium shows is a note and
  /// a capture, and the checks are ENV.
  var chromiumPasskeyFlows: String { ProcessInfo.processInfo.environment["DEW_ENGINE_CHROMIUM_PASSKEYS"] ?? "" }

  /// A click into a page element, as a person's (CDP mouse events are trusted).
  func clickElement(_ h: any BrowserHandle, _ selector: String) async {
    let xy = await evalValue(h, "(() => { const b = document.querySelector('\(selector)').getBoundingClientRect(); return [b.x + 10, b.y + b.height / 2]; })()") as? [Double] ?? [0, 0]
    for type in ["mousePressed", "mouseReleased"] {
      let p = "{\"type\":\"\(type)\",\"x\":\(xy.first ?? 0),\"y\":\(xy.count > 1 ? xy[1] : 0),\"button\":\"left\",\"clickCount\":1}"
      _ = await DewEngineBootstrap.devTools(h, method: "Input.dispatchMouseEvent", params: p)
    }
  }

  /// Dew shows none of Chromium's passkey UI, and sites see a browser with no passkeys, security keys or phones to
  /// offer (the renderer helper's kPasskeyGate). On a sign-in page like big sites' (`passkey.html`, on localhost: an IP
  /// address is no relying party): the API is there; passkey autofill unavailable; a conditional request started anyway
  /// stays pending, and a click into the email field and typing show no Chromium dropdown; modal sign-ins (a security
  /// key, a passkey or phone choice, a phone's QR code), an immediate sign-in (158) and a create reject at once with
  /// NotAllowedError and no dialog; a fresh frame has the same; a password manager's page script (as Bitwarden's) still
  /// answers conditional requests itself; the stand-ins look like the originals. The profile kinds are checked in
  /// `profiles`, Chrome-created tabs in `chrometabs`. With Chromium patch 0029 modal sign-ins and creates
  /// reach Chromium, whose dialog goes to the app (the harness cancels it, as an app without a card would): still
  /// NotAllowedError and no Chromium window, and the app was asked; a phone is offered (`hybridTransport`), passkey
  /// autofill and immediate sign-ins still aren't.
  func passkeyChecks() async {
    let control = !chromiumPasskeyFlows.isEmpty
    let appDialog = DewEngineBootstrap.diagnostics(engine)["passkeyDialog"] as? Bool == true
    let page = altFixtures.appendingPathComponent("passkey.html")
    let t = await openTab(page)
    func result(_ key: String) async -> String { await evalValue(t.handle, "window.__passkey[\(jsString(key))] || 'none'") as? String ?? "nil" }
    func ms(_ key: String) async -> Int { await evalValue(t.handle, "window.__passkey[\(jsString(key + "Ms"))] ?? -1") as? Int ?? -1 }
    func reload(_ query: String) async {
      t.handle.load(URL(string: page.absoluteString + "?" + query)!)
      _ = await waitLoaded(t.handle)
      await sleepSeconds(0.3)
    }
    func outcome(_ name: String, _ ok: Bool, _ detail: String) {
      if control {
        envBlocked(name, "control (DEW_ENGINE_CHROMIUM_PASSKEYS=\(chromiumPasskeyFlows)): \(detail)")
        notes.append("passkey control \(name): \(detail)")
      } else {
        check(name, ok, detail)
      }
    }

    let api = await evalValue(t.handle, "[typeof PublicKeyCredential, typeof navigator.credentials.get, typeof navigator.credentials.create, typeof PublicKeyCredential.isConditionalMediationAvailable].join(',')") as? String ?? "nil"
    check("passkey-api-present", api == "function,function,function,function", "typeof: \(api)")

    let caps = await evalValue(t.handle, "Promise.all([PublicKeyCredential.isConditionalMediationAvailable(), PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(), PublicKeyCredential.getClientCapabilities()]).then(([cma, uvpaa, caps]) => ({cma, uvpaa, caps}))") as? [String: Any] ?? [:]
    let capabilities = caps["caps"] as? [String: Any] ?? [:]
    // With the app's dialog (patch 0029) platform passkeys are Chromium's answer (none without system passkeys) and a
    // phone is offered; passkey autofill and immediate sign-ins stay off either way.
    let offKeys = appDialog ? ["conditionalGet", "conditionalCreate", "immediateGet"]
      : ["conditionalGet", "conditionalCreate", "hybridTransport", "immediateGet", "passkeyPlatformAuthenticator", "userVerifyingPlatformAuthenticator"]
    let on = offKeys.filter { capabilities[$0] as? Bool != false }
    let platformOK = appDialog ? capabilities["hybridTransport"] as? Bool == true : caps["uvpaa"] as? Bool == false
    outcome("passkey-conditional-unavailable", caps["cma"] as? Bool == false && platformOK && on.isEmpty,
            "\(appDialog ? "app dialog (patch 0029): " : "")isConditionalMediationAvailable=\(caps["cma"] ?? "nil") isUVPAA=\(caps["uvpaa"] ?? "nil") capabilities not false: \(on) (all: \(capabilities.keys.sorted().map { "\($0)=\(capabilities[$0]!)" }.joined(separator: " ")))")

    // Passkey autofill started anyway (some sites don't ask first): a click into the email field and typing, as a person.
    // Chromium opens its dropdown only in a key window: without one, its absence proves nothing (ENV).
    _ = await eval(t.handle, "startConditional(true)", gesture: true)
    await sleepSeconds(0.5)
    var keyAtClick = false
    let dropdown = await widgetsShown(linger: 2.5) {
      keyAtClick = self.inputReady()
      await self.clickElement(t.handle, "#email")
      await sleepSeconds(1.0)
      await self.typeInto(t.handle, selector: "#email", "d")
      await sleepSeconds(0.5)
      self.captureWithChildren(control ? "passkey-email-field-chromium" : "passkey-email-field")
    }
    let pending = await result("conditional")
    let dropdownDetail = "conditional request \(pending); Chromium windows: \(dropdown.isEmpty ? "none" : describe(dropdown))"
    if !keyAtClick && dropdown.isEmpty {
      envBlocked("passkey-conditional-no-dropdown", "host window not key (Chromium shows its dropdown only in a key window): \(dropdownDetail)")
    } else {
      outcome("passkey-conditional-no-dropdown", dropdown.isEmpty && pending == "pending", dropdownDetail)
    }
    _ = await eval(t.handle, "abortConditional(); true")
    let aborted = await evalWait(t.handle, "window.__passkey.conditional", equals: "\"rejected:AbortError\"", timeout: 3) ?? "nil"
    outcome("passkey-conditional-aborts", aborted == "\"rejected:AbortError\"", "after abort: \(aborted)")

    // Modal sign-ins and a create: rejected at once, no dialog. Counting macOS's passkey setup question meanwhile.
    let systemChecks = SystemPasskeyChecks.shared
    let systemChecksCounted = systemChecks.install()
    let systemChecksBefore = systemChecks.count
    var requestsToChromium = 0
    for kind in ["usb", "discoverable", "hybrid", "create"] {
      // A phone needs Bluetooth: before Chromium shows a step, macOS asks whether Dew may use it (its own alert, not
      // Chromium's), and a quit while that alert is up hangs. A copy macOS hasn't asked yet (each test run's newly signed
      // copy) isn't sent there, unless SELFTEST_PASSKEY_HYBRID=1 asks for it (to look at that quit).
      if appDialog && kind == "hybrid" && CBManager.authorization == .notDetermined
          && ProcessInfo.processInfo.environment["SELFTEST_PASSKEY_HYBRID"] != "1" {
        envBlocked("passkey-modal-get-rejects-hybrid", "macOS would ask whether Dew may use Bluetooth before a phone's step (not decided for this copy); not started")
        continue
      }
      await reload("flow=\(kind)")
      let call = kind == "create" ? "createPasskey()" : "modalGet('\(kind)')"
      let key = kind == "create" ? "create" : "get-\(kind)"
      var settled = ""
      let asked = harness.passkeyRequests
      let dialogs = await widgetsShown(linger: 2) {
        _ = await self.eval(t.handle, "setTimeout(() => \(call), 0); true", gesture: true)
        settled = await self.evalWait(t.handle, "window.__passkey[\(self.jsString(key))] || 'none'", equals: "\"rejected:NotAllowedError\"",
                                      timeout: appDialog ? 8 : 2) ?? "nil"
        await sleepSeconds(1.0)
        if kind == "usb" || kind == "hybrid" {
          self.captureWithChildren(control ? "passkey-\(kind)-chromium" : "passkey-\(kind)")
        }
      }
      let took = await ms(key)
      let name = kind == "create" ? "passkey-create-rejects" : "passkey-modal-get-rejects-\(kind)"
      // The app's dialog: Chromium first looks for keys and phones, then hands the dialog over (the harness cancels it).
      let appAsked = harness.passkeyRequests - asked
      requestsToChromium += appAsked
      outcome(name, settled == "\"rejected:NotAllowedError\"" && took >= 0 && took < (appDialog ? 8000 : 1000) && dialogs.isEmpty
                && (!appDialog || appAsked == 1),
              "\(key): \(settled) after \(took) ms; Chromium windows: \(dialogs.isEmpty ? "none" : describe(dialogs))\(appDialog ? "; the app was asked \(appAsked)×" : "")")
    }
    // Without Apple's browser passkey entitlement Chromium has no system passkey sheet, so it needn't ask macOS whether
    // it's set up for passkeys: a synchronous XPC call on the main thread at each request (macOS 26.2+, patch 0069).
    let systemCheckCalls = systemChecks.count - systemChecksBefore
    let systemCheckDetail = "isDeviceConfiguredForPasskeys asked \(systemCheckCalls)× over \(requestsToChromium) requests Chromium saw"
    let systemCheckGate = DewEngineBootstrap.diagnostics(engine)["systemPasskeyCheckGate"] as? Bool == true
    if !systemChecksCounted {
      envBlocked("passkey-no-system-check", "macOS before 26.2: Chromium has no such question to ask")
    } else if requestsToChromium == 0 {
      envBlocked("passkey-no-system-check", "no request reached Chromium (no patch 0029 exports): \(systemCheckDetail)")
    } else if SystemPasskeyChecks.browserPasskeyEntitled {
      envBlocked("passkey-no-system-check", "signed with the browser passkey entitlement: the system sheet is on and Chromium asks: \(systemCheckDetail)")
    } else if !systemCheckGate {
      envBlocked("passkey-no-system-check", "engine without patch 0069: \(systemCheckDetail)")
    } else {
      outcome("passkey-no-system-check", systemCheckCalls == 0, systemCheckDetail)
    }

    // Immediate sign-ins (Chromium 158's uiMode 'immediate', after a click: passwords only, a passkey, a uiMode that
    // turns into 'immediate'): rejected at once, no sign-in sheet.
    for kind in ["password", "passkey", "tamper"] {
      await reload("flow=immediate-\(kind)")
      let key = "immediate-\(kind)"
      var settled = ""
      let dialogs = await widgetsShown(linger: 2) {
        await self.clickElement(t.handle, "#email")
        _ = await self.eval(t.handle, "setTimeout(() => immediateGet('\(kind)'), 0); true", gesture: true)
        settled = await self.evalWait(t.handle, "window.__passkey[\(self.jsString(key))] || 'none'", equals: "\"rejected:NotAllowedError\"", timeout: 2) ?? "nil"
        await sleepSeconds(1.0)
        if kind == "password" { self.captureWithChildren(control ? "passkey-immediate-chromium" : "passkey-immediate") }
      }
      let took = await ms(key)
      outcome("passkey-immediate-rejects-\(kind)", settled == "\"rejected:NotAllowedError\"" && took >= 0 && took < 1000 && dialogs.isEmpty,
              "\(key): \(settled) after \(took) ms; Chromium windows: \(dialogs.isEmpty ? "none" : describe(dialogs))")
    }
    // Digital Credentials (a phone shows an ID), with a dialog of Chromium's own: rejected at once, no dialog. (Secure
    // Payment Confirmation isn't stopped: with no passkey to match it ends with AbortError and no window.)
    for (kind, call) in [("digital", "digitalGet()")] {
      await reload("flow=\(kind)")
      var settled = ""
      let dialogs = await widgetsShown(linger: 2) {
        _ = await self.eval(t.handle, "setTimeout(() => \(call), 0); true", gesture: true)
        settled = await self.evalWait(t.handle, "window.__passkey[\(self.jsString(kind))] || 'none'", equals: "\"rejected:NotAllowedError\"", timeout: 2) ?? "nil"
        await sleepSeconds(1.0)
        self.captureWithChildren(control ? "passkey-\(kind)-chromium" : "passkey-\(kind)")
      }
      let took = await ms(kind)
      outcome("passkey-digital-rejects", settled == "\"rejected:NotAllowedError\"" && took >= 0 && took < 1000 && dialogs.isEmpty,
              "\(kind): \(settled) after \(took) ms; Chromium windows: \(dialogs.isEmpty ? "none" : describe(dialogs))")
    }

    // Measurements, not in routine runs (SELFTEST_PASSKEY_MEASURE=1): what the stand-ins cost at commit (a
    // note, both arms: 200 frames with no src, then 200 loading a small page), and the case they don't cover (below).
    let measure = ProcessInfo.processInfo.environment["SELFTEST_PASSKEY_MEASURE"] == "1"
    if measure {
      await reload("flow=cost")
      var costs: [[String: Any]] = []
      for _ in 0..<3 { costs.append(await evalValue(t.handle, "frameCost(200)") as? [String: Any] ?? [:]) }
      func median(_ key: String) -> Double { let v = costs.compactMap { ($0[key] as? NSNumber)?.doubleValue }.sorted(); return v.isEmpty ? -1 : v[v.count / 2] }
      let allLetThrough = chromiumPasskeyFlows.split(separator: ",").contains("all")
      let cost = "passkey stand-in cost (\(control ? "control: DEW_ENGINE_CHROMIUM_PASSKEYS=\(chromiumPasskeyFlows)\(allLetThrough ? ", no stand-ins, no context made at commit" : ", the other flows stopped")" : "stand-ins on")): 200 frames without src \(median("blank")) ms, 200 frames loading basic.html \(median("loaded")) ms (medians of 3: \(costs))"
      notes.append(cost)
      progress("NOTE \(cost)")
    }

    if control {
      // Whatever Chromium left open goes with the page.
      t.handle.close(force: true)
      return
    }

    // A fresh frame (a page reaching for an untouched original) has its own stand-ins.
    await reload("flow=frame")
    let frame = await evalValue(t.handle, """
      (async () => {
        const f = document.createElement('iframe'); document.body.append(f);
        const w = f.contentWindow;
        const cma = await w.PublicKeyCredential.isConditionalMediationAvailable();
        const t0 = performance.now();
        const got = await w.navigator.credentials.get({publicKey: {challenge: new Uint8Array(32), rpId: location.hostname, allowCredentials: [{type: 'public-key', id: new Uint8Array(16), transports: ['usb']}]}}).then(() => 'resolved', e => 'rejected:' + e.name);
        return {cma, got, ms: Math.round(performance.now() - t0)};
      })()
      """, gesture: true) as? [String: Any] ?? [:]
    check("passkey-fresh-frame", frame["cma"] as? Bool == false && frame["got"] as? String == "rejected:NotAllowedError"
            && (frame["ms"] as? Int ?? 99999) < (appDialog ? 8000 : 1000),
          "about:blank frame: \(frame)")

    // Windows whose document hasn't committed yet: an iframe on its way to a slow src, a popup with no URL. Reached in a
    // later task, they have the stand-ins (added in a microtask once their interfaces are there). Reached in the same
    // script that made them, before it ends, they don't (not covered; with SELFTEST_PASSKEY_MEASURE=1 a note, with what
    // Chromium did: its security key dialog, raised on purpose, so not in routine runs).
    await reload("flow=unready")
    var unready: [String: Any] = [:]
    let unreadyDialogs = await widgetsShown(linger: 1.5) {
      unready = await self.evalValue(t.handle, "unreadyLater()", gesture: true) as? [String: Any] ?? [:]
    }
    check("passkey-unready-window",
          unready["frame"] as? String == "rejected:NotAllowedError" && unready["frameCma"] as? Bool == false &&
            (unready["popup"] as? String == "rejected:NotAllowedError" && unready["popupCma"] as? Bool == false || unready["popup"] as? String == "no popup") &&
            unreadyDialogs.isEmpty,
          "reached in a later task: \(unready); Chromium windows: \(unreadyDialogs.isEmpty ? "none" : describe(unreadyDialogs))")
    if measure {
      await reload("flow=unready-same")
      var same: [String: Any] = [:]
      let sameDialogs = await widgetsShown(linger: 1.5) {
        same = await self.evalValue(t.handle, "unreadySameScript()", gesture: true) as? [String: Any] ?? [:]
        if !self.visibleChromiumWidgets().isEmpty { self.captureWithChildren("passkey-unready-same-script") }
      }
      _ = await eval(t.handle, "window.__unreadyPopup && window.__unreadyPopup.close(); true")
      let sameNote = "passkey-unready-same-script (not covered): \(same); Chromium windows: \(sameDialogs.isEmpty ? "none" : describe(sameDialogs))"
      notes.append(sameNote)
      progress("NOTE \(sameNote)")
    }

    // With the app's dialog (patch 0029) a call with `this` not a container reaches Blink, which throws its own TypeError
    // (as in Chrome); the others still end NotAllowedError (the harness cancels the dialog).
    // A page trying to slip past: a publicKey getter that answers undefined the first time (the stand-in reads it once,
    // Blink sees that answer), the container's toStringTag changed, options given as a function, `this` not a container.
    await reload("flow=tamper")
    let tamper = await evalValue(t.handle, """
      (async () => {
        const out = {};
        let reads = 0;
        out.secondRead = await race(navigator.credentials.get({ get publicKey() { return reads++ === 0 ? undefined : usbOptions().publicKey; } }));
        out.reads = reads;
        out.functionOptions = await race(navigator.credentials.get(Object.assign(function () {}, usbOptions())));
        out.otherThis = await race(CredentialsContainer.prototype.get.call({}, usbOptions()));
        Object.defineProperty(CredentialsContainer.prototype, Symbol.toStringTag, { value: 'Other', configurable: true });
        out.tag = await race(navigator.credentials.get(usbOptions()));
        return out;
      })()
      """, gesture: true) as? [String: Any] ?? [:]
    check("passkey-gate-tamper",
          tamper["reads"] as? Int == 1 && (tamper["secondRead"] as? String ?? "").hasPrefix("rejected:") && tamper["secondRead"] as? String != "rejected:NotAllowedError" &&
            tamper["functionOptions"] as? String == "rejected:NotAllowedError" &&
            tamper["otherThis"] as? String == (appDialog ? "rejected:TypeError" : "rejected:NotAllowedError") &&
            tamper["tag"] as? String == "rejected:NotAllowedError",
          "\(tamper) (second read: Blink sees no publicKey, its own error)")

    // A password manager's page script (as Bitwarden's) answers conditional requests itself: passkey autofill is
    // available then, its answer wins the race (Dew's stand-in keeps the browser's side pending), and a modal request it
    // hands back to the browser ends cleanly.
    await reload("flow=manager")
    let manager = await evalValue(t.handle, """
      (async () => {
        installManager(300);
        const cma = await PublicKeyCredential.isConditionalMediationAvailable();
        const caps = await PublicKeyCredential.getClientCapabilities();
        await startConditional(false);
        await new Promise(r => setTimeout(r, 800));
        await modalGet('usb', 'handedBack');
        return {cma, conditionalGet: caps.conditionalGet, conditional: window.__passkey.conditional, handedBack: window.__passkey.handedBack};
      })()
      """, gesture: true) as? [String: Any] ?? [:]
    check("passkey-manager-wrapper",
          manager["cma"] as? Bool == true && manager["conditionalGet"] as? Bool == true &&
            manager["conditional"] as? String == "resolved:string" && manager["handedBack"] as? String == "rejected:NotAllowedError",
          "with a manager's wrapper: \(manager)")

    // The stand-ins look like the originals; calls that aren't WebAuthn go to them.
    await reload("flow=shape")
    let shape = await evalValue(t.handle, """
      (async () => {
        const g = navigator.credentials.get, c = PublicKeyCredential.isConditionalMediationAvailable;
        let constructed; try { new g(); constructed = 'constructed'; } catch (e) { constructed = e.name; }
        const other = await navigator.credentials.get({password: true}).then(r => 'resolved:' + (r === null ? 'null' : typeof r), e => 'rejected:' + e.name);
        // Blink builds these locally: the stand-in hands password and federated through as given, not as booleans.
        const made = r => 'resolved:' + (r === null ? 'null' : r.constructor.name), failed = e => 'rejected:' + e.name;
        const password = await navigator.credentials.create({password: {id: 'ada', password: 'test-only'}}).then(made, failed);
        const federated = await navigator.credentials.create({federated: {id: 'ada', provider: 'https://idp.test'}}).then(made, failed);
        return [g.name, g.length, Function.prototype.toString.call(g).includes('[native code]'), constructed, 'prototype' in g,
                c.name, c.length, Object.getOwnPropertyDescriptor(CredentialsContainer.prototype, 'get').enumerable, other,
                password, federated];
      })()
      """) as? [Any] ?? []
    let shapeText = shape.map { "\($0)" }.joined(separator: ",")
    check("passkey-stand-in-shape", shapeText == "get,0,1,TypeError,0,isConditionalMediationAvailable,0,1,resolved:null," +
            "resolved:PasswordCredential,resolved:FederatedCredential",
          "name,length,native,new,prototype,cma name,cma length,enumerable,password get,password create,federated create: " +
            "\(shapeText)")
    t.handle.close(force: true)
  }

  // MARK: Chromium's own UI staying off: helpers

  /// Visible Chromium widget windows (bubbles, dropdowns, dialogs).
  func visibleChromiumWidgets() -> [NSWindow] {
    NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidget") }
  }

  /// The Chromium widget windows that show (new, visible) while `body` runs and for `linger` seconds after it, with
  /// their accessible text.
  func widgetsShown(linger: TimeInterval, _ body: () async -> Void) async -> [NSWindow] {
    let before = Set(visibleChromiumWidgets().map(ObjectIdentifier.init))
    let seen = WidgetWindowsSeen()
    let watcher = Task { @MainActor in
      while !Task.isCancelled {
        for w in self.visibleChromiumWidgets() where !before.contains(ObjectIdentifier(w)) { seen.windows[ObjectIdentifier(w)] = w }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
    await body()
    await sleepSeconds(linger)
    watcher.cancel()
    return Array(seen.windows.values)
  }

  /// Accessible elements of a window, depth first (Views windows expose their buttons and labels this way; the
  /// NSAccessibility protocol through dynamic lookup, as the engine's own dialog presser does in Objective-C).
  func axElements(_ root: AnyObject, depth: Int = 0) -> [AnyObject] {
    guard depth < 30 else { return [] }
    var out: [AnyObject] = [root]
    let children = (root.accessibilityChildren?() ?? nil) ?? []
    for c in children { out += axElements(c as AnyObject, depth: depth + 1) }
    return out
  }

  func axText(_ e: AnyObject) -> String {
    let parts: [String?] = [e.accessibilityTitle?() ?? nil, e.accessibilityLabel?() ?? nil]
    return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
  }

  func axIsButton(_ e: AnyObject) -> Bool { (e.accessibilityRole?() ?? nil) == .button }

  func describe(_ windows: [NSWindow]) -> String {
    windows.map { w in
      let texts = axElements(w).map(axText).filter { !$0.isEmpty }
      return "\(w.className) \(Int(w.frame.width))x\(Int(w.frame.height)) [\(texts.prefix(8).joined(separator: ", "))]"
    }.joined(separator: "; ")
  }

  /// Types into the page's focused field as a person would (CDP Input.insertText: trusted input, no key window needed).
  func typeInto(_ h: any BrowserHandle, selector: String, _ text: String) async {
    _ = await eval(h, "document.querySelector('\(selector)').focus(); true", gesture: true)
    let params = String(data: try! JSONSerialization.data(withJSONObject: ["text": text]), encoding: .utf8)!
    _ = await DewEngineBootstrap.devTools(h, method: "Input.insertText", params: params)
  }

  /// Signs in on `chrome-login.html` (typed username and password, then a real form submission to another page).
  func submitLogin(_ h: any BrowserHandle, user: String, password: String) async -> String {
    await typeInto(h, selector: "#u", user)
    await typeInto(h, selector: "#p", password)
    let typed = await eval(h, "[document.querySelector('#u').value.length, document.querySelector('#p').value.length].join(',')") ?? "nil"
    _ = await eval(h, "document.querySelector('#login').requestSubmit(); true", gesture: true)
    _ = await waitUntil(5) { h.state.url?.lastPathComponent == "basic2.html" && !h.state.isLoading }
    return "typed=\(typed) landed=\(h.state.url?.lastPathComponent ?? "nil")"
  }

  /// Chrome's "Save password?" bubble. It is first turned back on in a scratch separate-cookies profile (exempt from
  /// Dew's values), where it must show: otherwise its absence in the shared profile proves nothing and the check is ENV.
  /// Then the same sign-in in the shared profile, with Dew's values, shows nothing. The saved login is used once more:
  /// with Chrome's saving off again in the scratch profile, does Chrome still fill what it saved (a finding, in the
  /// notes)? Translate has no such check: with `translate.enabled` on, a French page showed no bubble in this engine
  /// either (2026-11-04), so its absence proves nothing; the pref is checked in `profiles`.
  func chromeBubbleChecks() async {
    let scratch = ProfileKind.isolated(id: "dew-chromium-ui-on-\(UUID().uuidString.prefix(8))")
    let warm = harness.newTab(url: fixture("basic.html?scratch=1"), profile: scratch)
    _ = await waitLoaded(warm.handle)
    let on1 = DewEngineBootstrap.setChromiumPreference(engine, "credentials_enable_service", true, profile: scratch, exempt: true)
    warm.handle.close(force: true)
    let password = "dew-\(UUID().uuidString.prefix(8))"

    // Save password: control, then Dew's profile.
    let c = harness.newTab(url: fixture("chrome-login.html"), profile: scratch)
    _ = await waitLoaded(c.handle)
    var controlLogin = ""
    let controlSave = await widgetsShown(linger: 4) { controlLogin = await self.submitLogin(c.handle, user: "dew@example.com", password: password) }
    let saveButton = controlSave.flatMap { axElements($0) }.first { e in axIsButton(e) && axText(e).localizedCaseInsensitiveContains("save") }
    let pressed = (saveButton?.accessibilityPerformPress?() ?? false)
    await sleepSeconds(1)
    let s = harness.newTab(url: fixture("chrome-login.html"))
    _ = await waitLoaded(s.handle)
    var dewLogin = ""
    let dewSave = await widgetsShown(linger: 4) { dewLogin = await self.submitLogin(s.handle, user: "dew@example.com", password: password) }
    if controlSave.isEmpty {
      envBlocked("no-chrome-save-password-bubble",
                 "control: Chrome's saving on showed no bubble either (\(controlLogin), set=\(on1)); Dew's profile: \(describe(dewSave))")
    } else {
      check("no-chrome-save-password-bubble", dewSave.isEmpty,
            "control (saving on) showed \(describe(controlSave)) after \(controlLogin); Dew's profile (\(dewLogin)): \(describe(dewSave))")
    }
    s.handle.close(force: true)

    // Item: Chrome's saving off again in the scratch profile (Dew's values back, as in the app); the login Chrome saved
    // above is offered or filled?
    DewEngineBootstrap.setChromiumPreference(engine, "credentials_enable_service", false, profile: scratch, exempt: false)
    _ = await waitUntil(3) { DewEngineBootstrap.chromiumUIPreferences(self.engine, profile: scratch)["credentials_enable_service"] == .some(false) }
    let serviceNow = DewEngineBootstrap.chromiumUIPreferences(engine, profile: scratch)["credentials_enable_service"].map { "\($0.map(String.init) ?? "nil")" } ?? "missing"
    c.handle.load(fixture("chrome-login.html?again=1"))
    _ = await waitLoaded(c.handle)
    var filled = "nil"
    let dropdown = await widgetsShown(linger: 3) {
      await sleepSeconds(1.5)
      filled = await self.eval(c.handle, "[':autofill', ':-webkit-autofill'].map(p => { try { return document.querySelector('#u').matches(p) + '/' + document.querySelector('#p').matches(p) } catch (e) { return 'n/a' } }).join(' ')") ?? "nil"
      // A click into the username field, as a person's (CDP mouse events are trusted).
      let r = await self.eval(c.handle, "JSON.stringify((() => { const b = document.querySelector('#u').getBoundingClientRect(); return [b.x + 10, b.y + b.height / 2]; })())") ?? "[0,0]"
      let xy = (try? JSONSerialization.jsonObject(with: Data((r.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).replacingOccurrences(of: "\\\"", with: "\"")).utf8))) as? [Double] ?? [0, 0]
      for type in ["mousePressed", "mouseReleased"] {
        let p = "{\"type\":\"\(type)\",\"x\":\(xy[0]),\"y\":\(xy.count > 1 ? xy[1] : 0),\"button\":\"left\",\"clickCount\":1}"
        _ = await DewEngineBootstrap.devTools(c.handle, method: "Input.dispatchMouseEvent", params: p)
      }
    }
    let finding = "chrome-saved-login-with-saving-off: saved via Chrome's bubble=\(pressed) (\(saveButton.map(axText) ?? "no Save button")); credentials_enable_service now \(serviceNow); field autofill state [u/p] \(filled); after a click into the field: \(dropdown.isEmpty ? "no Chromium window" : describe(dropdown))"
    notes.append(finding)
    progress("NOTE \(finding)")
    c.handle.close(force: true)

    await engine.deleteProfileData(scratch)
  }

  /// macOS modal sessions (a print panel) that start while `body` runs and for `seconds` after it; each is ended at once
  /// (from a run-loop timer: a modal session started inside a main-queue job holds Swift tasks until it ends), so a
  /// failing check can't leave the suite waiting.
  func modalsDuring(_ seconds: TimeInterval, _ body: () async -> Void) async -> [String] {
    let seen = ModalsSeen()
    let t0 = Date()
    let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        if let m = NSApp.modalWindow {
          seen.modals.append("\(m.className) \"\(m.title)\" at \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
          NSApp.abortModal()
        }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .modalPanel)
    seen.timer = timer
    await body()
    await sleepSeconds(seconds)
    _ = await waitUntil(10) { NSApp.modalWindow == nil }
    seen.timer?.invalidate()
    return seen.modals
  }

  /// Printing: Chrome's print preview, tab-modal over the page that prints; never a macOS panel. Seen from the
  /// page: its `beforeprint`, which the fixtures count in their title (the browser sees a title while the page's script
  /// waits on the preview). A page that isn't shown asking to print waits until it is shown: no beforeprint while
  /// hidden, the preview once shown, and a held print goes
  /// with its document. A preview is closed by the tab going to another page (or closing).
  func printChecks(_ t: HarnessTab) async {
    func printed(_ h: any BrowserHandle, _ prefix: String = "beforeprint") -> Int {
      let title = h.state.title ?? ""
      guard title.hasPrefix(prefix + " ") else { return 0 }
      return Int(title.dropFirst(prefix.count + 1)) ?? 0
    }
    // Chrome's print preview open somewhere: its chrome://print target (DevTools Target.getTargets from a page).
    func previewTargets(_ h: any BrowserHandle) async -> Int {
      let (result, _) = await DewEngineBootstrap.devTools(h, method: "Target.getTargets", params: nil)
      return (result ?? "").components(separatedBy: "chrome://print").count - 1
    }
    func closeTab(_ tab: HarnessTab) async {
      harness.selectTab(t)  // the harness shows its last tab when the shown one closes
      tab.handle.close(force: true)
      _ = await waitUntil(5) { DewEngineBootstrap.isClosed(tab.handle) }
    }

    // ⌘P from Dew: Chrome's preview over the page, no macOS panel.
    let page = harness.newTab(url: fixture("chromium-ui.html?print=app"))
    _ = await waitLoaded(page.handle)
    var appPreview = false
    let appModals = await modalsDuring(1) {
      page.handle.printPage()
      appPreview = await waitUntil(8) { printed(page.handle) >= 1 }
    }
    check("print-opens-chrome-preview", appPreview && appModals.isEmpty,
          "page title \"\(page.handle.state.title ?? "nil")\"; macOS modal sessions: \(appModals)")
    await closeTab(page)

    // A tab opened in the background and never shown (a receipt page opened in the background): its print() waits, the
    // preview opens once the tab is shown.
    let neverShown = harness.newTab(url: fixture("chromium-ui.html?never-shown=1"), select: false)
    _ = await waitLoaded(neverShown.handle)
    await sleepSeconds(1)
    let neverShownState = await eval(neverShown.handle, "document.visibilityState") ?? "nil"
    let neverShownModals = await modalsDuring(3) {
      _ = await self.eval(neverShown.handle, "setTimeout(() => print(), 0); 'asked'", gesture: true)
    }
    check("print-held-never-shown",
          harness.current !== neverShown && printed(neverShown.handle) == 0 && neverShownModals.isEmpty,
          "never shown=\(harness.current !== neverShown); Chromium's visibilityState=\(neverShownState); title \"\(neverShown.handle.state.title ?? "nil")\"; macOS modal sessions: \(neverShownModals)")
    harness.selectTab(neverShown)
    let neverShownPreview = await waitUntil(8) { printed(neverShown.handle) >= 1 }
    check("print-held-never-shown-previews-once-shown", neverShownPreview, "title \"\(neverShown.handle.state.title ?? "nil")\"")
    await closeTab(neverShown)

    // A page that was shown, then another page shown in its place (the usual background tab): the same.
    let hidden = harness.newTab(url: fixture("chromium-ui.html?hidden=1"))
    _ = await waitLoaded(hidden.handle)
    harness.selectTab(t)
    let hiddenState = await evalWait(hidden.handle, "document.visibilityState", equals: "\"hidden\"", timeout: 5) ?? "nil"
    _ = await eval(hidden.handle, "setTimeout(() => print(), 0); 'asked'", gesture: true)
    await sleepSeconds(3)
    check("print-held-while-hidden", hiddenState == "\"hidden\"" && printed(hidden.handle) == 0,
          "page \(hiddenState); title \"\(hidden.handle.state.title ?? "nil")\"")
    harness.selectTab(hidden)
    let hiddenPreview = await waitUntil(8) { printed(hidden.handle) >= 1 }
    check("print-held-previews-once-shown", hiddenPreview, "title \"\(hidden.handle.state.title ?? "nil")\"")
    await closeTab(hidden)

    // Held, then the hidden page goes to another document: shown later, nothing prints.
    let dropped = harness.newTab(url: fixture("chromium-ui.html?hidden=2"))
    _ = await waitLoaded(dropped.handle)
    harness.selectTab(t)
    let droppedState = await evalWait(dropped.handle, "document.visibilityState", equals: "\"hidden\"", timeout: 5) ?? "nil"
    _ = await eval(dropped.handle, "print(); 'returned'", gesture: true)
    dropped.handle.load(fixture("chromium-ui.html?after-held-print=1"))
    _ = await waitLoaded(dropped.handle)
    harness.selectTab(dropped)
    await sleepSeconds(3)
    check("print-held-dropped-on-navigation",
          droppedState == "\"hidden\"" && printed(dropped.handle) == 0 && dropped.handle.state.url?.query == "after-held-print=1",
          "printed while \(droppedState); now \(dropped.handle.state.url?.absoluteString ?? "nil"), title \"\(dropped.handle.state.title ?? "nil")\"")
    await closeTab(dropped)

    // Native Blink print hold (patch 0056: window.print is the genuine native function) vs the JS Proxy stand-in
    // fallback on older engines or when disabled: assert the exact expected shape for this run's active mode.
    let printDiag = DewEngineBootstrap.diagnostics(harness.engine)
    let printEnv = ProcessInfo.processInfo.environment
    let nativePrintHold = (printDiag["nativePrintHold"] as? Bool) == true
      && printEnv["DEW_ENGINE_NO_NATIVE_BOOTSTRAP"] == nil
      && printEnv["DEW_ENGINE_NO_NATIVE_PRINT_HOLD"] == nil
    let expectedPrintStr = nativePrintHold ? "function print() { [native code] }" : "function () { [native code] }"
    let shape = await eval(t.handle, "[String(print), 'prototype' in print, (() => { try { new print(); return 'constructed'; } catch (e) { return e instanceof TypeError ? 'TypeError' : String(e); } })(), print.name, print.length, String(Function.prototype.toString), Function.prototype.toString.name].join('|')") ?? "nil"
    check("print-stand-in-shape",
          shape == "\"\(expectedPrintStr)|false|TypeError|print|0|function toString() { [native code] }|toString\"",
          "nativePrintHold=\(nativePrintHold) print=\(shape)")

    // Frames of a hidden page print themselves: the same-origin one (called from the page) and one from another site
    // (asked with postMessage); each frame's beforeprint is counted in the page's title. Held while hidden, the preview
    // once the page is shown.
    let framesURL = fixture("chromium-ui-frames.html?alt=" + (altFixture("print-frame.html").absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    for (label, ask) in [("same-origin", "document.getElementById('same').contentWindow.print(); 'asked'"),
                         ("cross-site", "document.getElementById('cross').contentWindow.postMessage('print', '*'); 'asked'")] {
      let frames = harness.newTab(url: framesURL)
      _ = await waitLoaded(frames.handle)
      await sleepSeconds(1)  // the frames load after the page
      harness.selectTab(t)
      let state = await evalWait(frames.handle, "document.visibilityState", equals: "\"hidden\"", timeout: 5) ?? "nil"
      _ = await eval(frames.handle, ask, gesture: true)
      await sleepSeconds(3)
      check("print-held-frame-\(label)", state == "\"hidden\"" && printed(frames.handle, "frame beforeprint") == 0,
            "page \(state); title \"\(frames.handle.state.title ?? "nil")\"")
      let targetsWhileHidden = await previewTargets(frames.handle)
      harness.selectTab(frames)
      let framePreview = await waitUntil(8) { printed(frames.handle, "frame beforeprint") >= 1 }
      let targetsShown = await previewTargets(frames.handle)
      check("print-held-frame-\(label)-previews-once-shown", framePreview || targetsShown > targetsWhileHidden,
            "title \"\(frames.handle.state.title ?? "nil")\"; chrome://print targets hidden \(targetsWhileHidden), shown \(targetsShown)")
      await closeTab(frames)
    }
  }

  // MARK: audio (diagnostic: audio service input/output latency)

  func suiteAudio() async {
    let t = harness.newTab(url: fixture("permissions.html"))
    _ = await waitLoaded(t.handle)
    if case .some = harness.options.passthroughSwitches["real-media"] {
      // Real devices: only the output path (no microphone TCC prompt in unattended runs).
      t.handle.load(fixture("media.html"))
      _ = await waitLoaded(t.handle)
      let o0 = Date()
      let tone = await eval(t.handle, "startTone()", gesture: true)
      let oms = Date().timeIntervalSince(o0) * 1000
      metrics["audio.outputStartMsRealDevices"] = oms
      check("audio-output-start-real-devices", tone == "\"tone\"" && oms < 3000, "result=\(tone ?? "nil") in \(Int(oms)) ms")
      return
    }
    // Output first: it doesn't touch the microphone.
    t.handle.load(fixture("media.html"))
    _ = await waitLoaded(t.handle)
    let o0 = Date()
    let tone = await eval(t.handle, "startTone()", gesture: true)
    let oms = Date().timeIntervalSince(o0) * 1000
    metrics["audio.outputStartMs"] = oms
    check("audio-output-start", tone == "\"tone\"" && oms < 3000, "result=\(tone ?? "nil") in \(Int(oms)) ms")
    // Capture: even with fake devices Chromium's audio service queries CoreAudio's input device, which blocks until
    // macOS microphone permission for this build is decided (each ad-hoc-signed rebuild is a new identity).
    let mic = DewEngineBootstrap.systemMediaPermissions()["microphone"] ?? "?"
    if mic != "authorized" && mic != "denied" {
      envBlocked("getusermedia-audio", "macOS microphone permission for this build is \(mic); CoreAudio input blocks until it is decided (grant Dew in System Settings > Privacy & Security > Microphone)")
      return
    }
    t.handle.load(fixture("permissions.html"))
    _ = await waitLoaded(t.handle)
    harness.mediaHandler = { r in r.respond(allowed: r.kinds, remember: false) }
    let a0 = Date()
    let audio = await eval(t.handle, "cam(false, true)", gesture: true)
    let ams = Date().timeIntervalSince(a0) * 1000
    metrics["audio.getUserMediaAudioMs"] = ams
    check("getusermedia-audio", audio == "\"ok:audio\"" || mic == "denied", "result=\(audio ?? "nil") in \(Int(ams)) ms (macOS microphone: \(mic))")
    harness.mediaHandler = nil
  }

  // MARK: media (PiP, Document PiP, audible, Meet-like)

  func suiteMedia() async {
    let t = harness.newTab(url: fixture("media.html"))
    _ = await waitLoaded(t.handle)
    let started = await eval(t.handle, "startVideo()", gesture: true)
    let hasVideo = await waitUntil(4) { t.handle.state.hasVideo }
    check("video-detected", started == "\"playing\"" && hasVideo, "start=\(started ?? "nil") hasVideo=\(t.handle.state.hasVideo)")
    if TestLaunch.isBackground {
      // Chrome's video PiP window joins every Space: it would appear on the user's desktop.
      envBlocked("video-pip-enter", "background mode (--e2e-background): Picture-in-Picture windows appear on every desktop")
      envBlocked("video-pip-exit", "background mode (--e2e-background)")
    } else {
      let windowsBefore = NSApp.windows.filter(\.isVisible).count
      t.handle.togglePictureInPicture()
      let pipOn = await waitUntil(5) { t.handle.state.isInPictureInPicture }
      let pipEvents = await eval(t.handle, "pipEvents.join(',')")
      let windowsDuring = NSApp.windows.filter(\.isVisible).count
      check("video-pip-enter", pipOn && pipEvents == "\"enter\"", "state=\(t.handle.state.isInPictureInPicture) events=\(pipEvents ?? "nil") windows \(windowsBefore)->\(windowsDuring)")
      t.handle.togglePictureInPicture()
      let pipOff = await waitUntil(5) { !t.handle.state.isInPictureInPicture }
      check("video-pip-exit", pipOff, "")
      // The player card's ✕: closes it, and asked again with none open, opens nothing.
      t.handle.togglePictureInPicture()
      let pipAgain = await waitUntil(5) { t.handle.state.isInPictureInPicture }
      t.handle.exitPictureInPicture()
      let closed = await waitUntil(5) { !t.handle.state.isInPictureInPicture }
      t.handle.exitPictureInPicture()
      await sleepSeconds(1)
      check("video-pip-close", pipAgain && closed && !t.handle.state.isInPictureInPicture,
            "opened \(pipAgain) closed \(closed) now \(t.handle.state.isInPictureInPicture)")
    }

    let tone = await eval(t.handle, "startTone()", gesture: true)
    let audible = await waitUntil(4) { t.handle.state.isAudible }
    check("audible-detected", tone == "\"tone\"" && audible, "tone=\(tone ?? "nil") audible=\(t.handle.state.isAudible)")
    _ = await eval(t.handle, "stopTone()")
    let silent = await waitUntil(4) { !t.handle.state.isAudible }
    check("audible-cleared", silent, "")

    let doc = await eval(t.handle, "openDocPiP()", gesture: true)
    let docOn = await waitUntil(5) { t.handle.state.isInPictureInPicture }
    let pipWindows = NSApp.windows.filter { $0.isVisible && $0.level.rawValue > NSWindow.Level.normal.rawValue }
    check("document-pip-opens", (doc ?? "").hasPrefix("\"opened:") && docOn, "result=\(doc ?? "nil") state=\(docOn) floatingWindows=\(pipWindows.map { "\($0.className) \(Int($0.frame.width))x\(Int($0.frame.height))" })")
    _ = await eval(t.handle, "docPipWin.close(); true")
    let docOff = await waitUntil(5) { !t.handle.state.isInPictureInPicture }
    check("document-pip-closes", docOff, "")
    // Closed by the app (the player card's ✕), and by the button that toggles: both close the document's window.
    for (name, close) in [("exit", { t.handle.exitPictureInPicture() }), ("toggle", { t.handle.togglePictureInPicture() })] {
      let reopened = await eval(t.handle, "openDocPiP()", gesture: true)
      let on = await waitUntil(5) { t.handle.state.isInPictureInPicture }
      close()
      let off = await waitUntil(5) { !t.handle.state.isInPictureInPicture }
      check("document-pip-closed-by-\(name)", on && off, "result=\(reopened ?? "nil") on=\(on) off=\(off)")
    }

    // Protected video (EME): no page capture while it's there (a capture makes it blink on screen); taken out of the
    // page, it's no longer protected and the held page-top sample is taken. Clear Key, no network: the video is the page's
    // top, which is re-checked every 5 s.
    let eme = harness.newTab(url: fixture("video.html?clearkey=1"))
    _ = await waitLoaded(eme.handle)
    func pageCaptures() -> Int { (DewEngineBootstrap.diagnostics(eme.handle)["topColorSampleCount"] as? Int) ?? 0 }
    func isProtected() -> Bool { (DewEngineBootstrap.diagnostics(eme.handle)["hasProtectedVideo"] as? Bool) == true }
    let protectedSeen = await waitUntil(8) { isProtected() }
    let capturesBefore = pageCaptures()
    await sleepSeconds(10)
    let capturesWhile = pageCaptures() - capturesBefore
    check("protected-video-no-capture", protectedSeen && capturesWhile == 0,
          "protected=\(protectedSeen); page captures in 10 s while it was: \(capturesWhile)")
    let capturesHeld = pageCaptures()
    _ = await eval(eme.handle, "document.getElementById('v').remove(), true")
    let cleared = await waitUntil(5) { !isProtected() }
    let sampled = await waitUntil(5) { pageCaptures() > capturesHeld }
    check("protected-video-removed", cleared && sampled, "cleared=\(cleared) held sample taken=\(sampled)")
    eme.handle.close(force: true)
    harness.selectTab(t)

    // Meet-like: WebGL, canvas filters, WebRTC loopback with (fake) camera + mic.
    t.handle.load(fixture("meet.html"))
    _ = await waitLoaded(t.handle)
    let gl = await eval(t.handle, "webgl()")
    let px = (gl ?? "").split(separator: ":").dropFirst().first?.split(separator: ",").compactMap { Int($0) } ?? []
    check("webgl", px.count == 4 && abs(px[0] - 26) <= 2 && abs(px[1] - 204) <= 2 && abs(px[2] - 77) <= 2, "gl=\(gl ?? "nil")")
    let c2d = await eval(t.handle, "canvas2d()")
    check("canvas-2d-filter", (c2d ?? "").hasPrefix("\"ok:"), "c2d=\(c2d ?? "nil")")
    harness.mediaHandler = { r in r.respond(allowed: r.kinds, remember: false) }
    let rtc = await eval(t.handle, "loopback()", gesture: true)
    if !micBlocked, !(rtc ?? "").hasPrefix("\"ok:frames="), let dc = await eval(t.handle, Self.dataChannelLoopbackJS), dc != "\"ping\"" {
      // A failed transport probe prevents media validation; it does not identify the cause. Local Network privacy,
      // mDNS resolution and engine transport remain candidates even when Settings displays an enabled switch.
      envBlocked("webrtc-loopback", "transport setup unresolved: data-channel probe=\(dc); rtc=\(rtc ?? "nil")")
    } else {
      micCheck("webrtc-loopback", (rtc ?? "").hasPrefix("\"ok:frames="), "rtc=\(rtc ?? "nil")")
    }
    // Hidden-call continuity needs an established call. Preserve the setup failure/block above rather than
    // misreporting zero received frames as a separate background-lifecycle regression.
    guard (rtc ?? "").hasPrefix("\"ok:frames=") else {
      envBlocked("call-continues-hidden", "Prerequisite WebRTC loopback did not establish; hidden-call continuity was not exercised")
      harness.mediaHandler = nil
      return
    }
    // Calls keep running while the tab is hidden.
    let other = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(other.handle)
    let hiddenFrames = await eval(t.handle, "(async () => { const a = await pcs[1].getStats(); let f0 = 0; a.forEach(s => { if (s.type === 'inbound-rtp' && s.kind === 'video') f0 = s.framesDecoded; }); await new Promise(r => setTimeout(r, 1500)); const b = await pcs[1].getStats(); let f1 = 0; b.forEach(s => { if (s.type === 'inbound-rtp' && s.kind === 'video') f1 = s.framesDecoded; }); return (document.visibilityState) + ':' + (f1 - f0); })()")
    let parts = (hiddenFrames ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")).split(separator: ":")
    micCheck("call-continues-hidden", parts.count == 2 && parts[0] == "hidden" && (Int(parts[1]) ?? 0) > 5, "hidden stats=\(hiddenFrames ?? "nil")")
    harness.mediaHandler = nil
  }
}

// MARK: extensions (M-E3)

extension SelfTestRunner {
  var probeExtensionURL: URL {
    EngineHarness.fixturesRoot(harness.options).deletingLastPathComponent().appendingPathComponent("extension/probe")
  }

  /// An extension turning the browser's own password saving off (`chrome.privacy`, the fixture does it each time it
  /// starts) is the one the engine reports holding it, in the profile and in `passwordSavingControllers`, with a change
  /// heard; disabled or uninstalled, none is, and Dew's own value (off) is back and Dew's to set again.
  func passwordSavingControllerChecks() async {
    let ext = engine.extensions
    let url = EngineHarness.fixturesRoot(harness.options).deletingLastPathComponent().appendingPathComponent("extension/password-default")
    var heard = 0
    ext.onPasswordSavingControllersChange = { heard += 1 }
    defer { ext.onPasswordSavingControllersChange = nil }
    func controller() -> String { DewEngineBootstrap.passwordSavingController(engine, profile: .shared) ?? "none" }
    func saving() -> String {
      DewEngineBootstrap.chromiumUIPreferences(engine, profile: .shared)["credentials_enable_service"].map { $0.map(String.init) ?? "unregistered" } ?? "missing"
    }
    let before = controller()
    var id: String?
    do { id = try await ext.loadUnpacked(at: url) } catch { notes.append("password-default loadUnpacked: \(error)") }
    guard let id else {
      check("password-saving-controller-reported", false, "fixture not loaded")
      return
    }
    let reported = await waitUntil(8) { ext.passwordSavingControllers == [id] && controller() == id }
    check("password-saving-controller-reported", before == "none" && reported && heard >= 1 && saving() == "false",
          "before=\(before) id=\(id) profile=\(controller()) controllers=\(ext.passwordSavingControllers.sorted()) heard=\(heard) saving=\(saving())")
    try? await ext.setEnabled(id, enabled: false)
    let released = await waitUntil(8) { ext.passwordSavingControllers.isEmpty && controller() == "none" }
    // Dew's own value again, now Dew's to set: a direct write is answered with off.
    let wrote = DewEngineBootstrap.setChromiumPreference(engine, "credentials_enable_service", true, profile: .shared, exempt: false)
    let back = await waitUntil(3) { saving() == "false" }
    check("password-saving-controller-released-on-disable", released && wrote && back,
          "profile=\(controller()) controllers=\(ext.passwordSavingControllers.sorted()) wrote=\(wrote) back to off=\(back)")
    try? await ext.setEnabled(id, enabled: true)
    let again = await waitUntil(8) { ext.passwordSavingControllers == [id] }
    check("password-saving-controller-reported-on-enable", again, "controllers=\(ext.passwordSavingControllers.sorted())")
    guard DewEngineBootstrap.asksExtensionPrompts else {
      try? await ext.setEnabled(id, enabled: false)
      envBlocked("password-saving-controller-released-on-uninstall", "engine without patch 0032: Chrome's own dialog asks to remove it")
      return
    }
    try? await ext.uninstall(id)
    let gone = await waitUntil(8) { ext.passwordSavingControllers.isEmpty && controller() == "none" && saving() == "false" }
    check("password-saving-controller-released-on-uninstall", gone,
          "profile=\(controller()) controllers=\(ext.passwordSavingControllers.sorted()) saving=\(saving())")
  }

  /// Chromium patch 0102 (Task Manager's names and restarts): every extension renderer is named by the engine itself
  /// (Chrome's ProcessMap), a built-in one too, with the profile whose copy it is. The reload finds the shared profile
  /// and a loaded workspace profile by the folder Dew made each with, and leaves a running copy alone. And a stopped one
  /// (the process behind its offscreen document ended, as End process does) is loaded again and runs. ENV on an engine
  /// without the patch.
  func extensionProcessesChecks(_ probeID: String) async {
    let ext = engine.extensions
    guard ext.extensionProcesses() != nil else {
      envBlocked("extension-processes-named", "this engine has no patch 0102 (dew_extension_processes_v1)")
      return
    }
    // The probe's worker watches tabs: a page loading wakes it.
    let page = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(page.handle)
    var processes: [ExtensionProcess] = []
    var renderers: [ProcessCensus.Process] = []
    var unnamed: [ProcessCensus.Process] = []
    let deadline = Date().addingTimeInterval(10)
    repeat {
      processes = ext.extensionProcesses() ?? []
      renderers = ProcessCensus.current().processes.filter(\.isExtension)
      let named = Set(processes.filter { !$0.name.isEmpty }.map(\.clientID))
      unnamed = renderers.filter { r in r.clientID.map { !named.contains($0) } ?? true }
      if unnamed.isEmpty && processes.contains(where: { $0.extensionID == probeID }) { break }
      try? await Task.sleep(for: .milliseconds(250))
    } while Date() < deadline
    let probe = processes.first { $0.extensionID == probeID }
    let probeRunning = probe.map { p in renderers.contains { $0.clientID == p.clientID && $0.pid == p.pid } } ?? false
    check("extension-processes-named",
          probe?.name == "Dew E2E Probe" && probe?.profile == .shared && probeRunning && unnamed.isEmpty,
          "probe=\(probe.map { "\($0.name) client \($0.clientID) pid \($0.pid) \($0.profile)" } ?? "none") " +
            "renderers=\(renderers.count) unnamed=\(unnamed.map(\.pid)) builtIn=\(processes.filter(\.isComponent).map(\.name))")
    harness.closeTab(page)

    // The engine's raw answer (0 not stopped, not -1 no such profile): the folders match Chrome's profiles.
    let workspace = "selftest-extension-processes"
    let wsPage = harness.newTab(url: fixture("basic.html?extension-processes"), profile: .isolated(id: workspace))
    _ = await waitLoaded(wsPage.handle)
    let shared = DewEngineBootstrap.reloadStoppedExtension(engine, probeID, profileID: nil)
    let inWorkspace = DewEngineBootstrap.reloadStoppedExtension(engine, probeID, profileID: workspace)
    let unloaded = DewEngineBootstrap.reloadStoppedExtension(engine, probeID, profileID: workspace + "-never-loaded")
    check("extension-reload-finds-each-profile", shared == 0 && inWorkspace == 0 && unloaded == -1,
          "shared=\(shared.map(String.init) ?? "nil") workspace=\(inWorkspace.map(String.init) ?? "nil") " +
            "unloaded=\(unloaded.map(String.init) ?? "nil")")
    harness.closeTab(wsPage)

    // A stopped extension: the process behind its offscreen document ends, Chrome marks it terminated, and the reload
    // starts it again: enabled, its document back in a new process.
    let url = EngineHarness.fixturesRoot(harness.options).deletingLastPathComponent().appendingPathComponent("extension/offscreen")
    var loaded: String?
    do { loaded = try await ext.loadUnpacked(at: url) } catch { notes.append("offscreen loadUnpacked: \(error)") }
    guard let id = loaded else {
      check("extension-reload-starts-a-stopped-one", false, "fixture not loaded")
      return
    }
    func running() -> (ExtensionProcess, ProcessCensus.Process)? {
      guard let p = (ext.extensionProcesses() ?? []).first(where: { $0.extensionID == id }),
            let c = ProcessCensus.current().processes.first(where: { $0.clientID == p.clientID && $0.pid == p.pid }) else { return nil }
      return (p, c)
    }
    var first: (ExtensionProcess, ProcessCensus.Process)?
    _ = await waitUntil(10, interval: 0.2) { first = running(); return first != nil }
    guard let first else {
      check("extension-reload-starts-a-stopped-one", false, "no process for its offscreen document")
      try? await ext.uninstall(id)
      return
    }
    let (before, census) = first
    let runningAnswer = DewEngineBootstrap.reloadStoppedExtension(engine, id, profileID: nil)
    let ended = engine.endRendererProcess(census.pid, startTime: census.startTime)
    // Chrome marks it terminated in a task after the process goes: until then the answer is 0.
    var answer: Int?
    _ = await waitUntil(5, interval: 0.05) {
      answer = DewEngineBootstrap.reloadStoppedExtension(engine, id, profileID: nil)
      return answer != 0
    }
    var after: (ExtensionProcess, ProcessCensus.Process)?
    let back = await waitUntil(10, interval: 0.2) {
      after = running()
      return after.map { $0.0.clientID != before.clientID } ?? false
    }
    await ext.refresh()
    let enabled = ext.installed.first { $0.id == id }?.isEnabled ?? false
    check("extension-reload-starts-a-stopped-one",
          runningAnswer == 0 && ended && answer == 1 && back && enabled && after?.0.name == "Dew E2E Offscreen",
          "running=\(runningAnswer.map(String.init) ?? "nil") ended=\(ended) answer=\(answer.map(String.init) ?? "nil") " +
            "back=\(back) client \(before.clientID)→\(after.map { String($0.0.clientID) } ?? "none") enabled=\(enabled)")
    try? await ext.uninstall(id)
  }

  /// Chromium's count of `getAuthToken` outcomes, which `ChromeOnlySignInWatch` reads, keeps its name and its states'
  /// numbers: a call refused for having no Chrome sign-in adds one at `refusedState` and nowhere else, one that may
  /// show nothing adds none there.
  func chromeSignInCountChecks() async {
    let ext = engine.extensions
    let url = EngineHarness.fixturesRoot(harness.options).deletingLastPathComponent().appendingPathComponent("extension/chrome-only-sign-in")
    guard let id = try? await ext.loadUnpacked(at: url) else { return check("chrome-sign-in-count", false, "fixture not loaded") }
    let page = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(page.handle)
    func counts() async -> [Int: Int] {
      let (json, _) = await DewEngineBootstrap.devTools(page.handle, method: "Browser.getHistogram",
                                                       params: "{\"name\":\"\(ChromeOnlySignInWatch.histogram)\"}")
      let histogram = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["histogram"] as? [String: Any]
      return (histogram?["buckets"] as? [[String: Any]] ?? []).reduce(into: [:]) { $0[$1["low"] as? Int ?? -1] = $1["count"] as? Int }
    }
    // The quiet call first: its answer says the worker runs and hears clicks (one in an install's first moments has no
    // listener yet).
    let start = await counts()
    let control = harness.newTab(url: URL(string: "chrome-extension://\(id)/control.html")!)
    _ = await waitLoaded(control.handle)
    _ = await eval(control.handle, "chrome.runtime.sendMessage('quiet')")
    let before = await counts()
    check("chrome-sign-in-count-quiet", before != start && before[ChromeOnlySignInWatch.refusedState] == start[ChromeOnlySignInWatch.refusedState],
          "before=\(start) after a quiet call=\(before)")

    do { _ = try await ext.openAction(id, for: page.handle, presentation: .hosted) } catch { notes.append("chrome-only-sign-in openAction: \(error)") }
    var after = before
    for _ in 0..<40 where after == before {
      try? await Task.sleep(for: .milliseconds(100))
      after = await counts()
    }
    var wanted = before
    wanted[ChromeOnlySignInWatch.refusedState, default: 0] += 1
    check("chrome-sign-in-count", after == wanted, "before=\(before) after a click=\(after) wanted=\(wanted)")
    harness.closeTab(control)
    harness.closeTab(page)
    try? await ext.uninstall(id)
  }

  /// An extension's `chrome.debugger` session (patch 0075): reported as it attaches, with the extension and its page,
  /// whatever the silent switch; ended from Dew as Chrome's own Cancel (the extension hears "canceled_by_user") and its
  /// end reported; an attach Dew refuses fails in the extension; one let through again is reported again; the page's
  /// close ends it. And whether the session reaches another page through `Target.attachToTarget` (its marker shows on
  /// the first page only).
  func extensionDebuggerChecks() async {
    let ext = engine.extensions
    guard ext.reportsDebuggerSessions else {
      envBlocked("extension-debugger-reported", "engine without patch 0075: chrome.debugger sessions aren't reported")
      return
    }
    var attaches: [ExtensionDebuggerSession] = []
    var detaches: [Int] = []
    var refuse = false
    ext.onDebuggerAttach = { session in
      attaches.append(session)
      return !refuse
    }
    ext.onDebuggerDetach = { detaches.append($0) }
    defer {
      ext.onDebuggerAttach = nil
      ext.onDebuggerDetach = nil
    }
    let url = EngineHarness.fixturesRoot(harness.options).deletingLastPathComponent().appendingPathComponent("extension/debugger")
    var loaded: String?
    do { loaded = try await ext.loadUnpacked(at: url) } catch { notes.append("debugger loadUnpacked: \(error)") }
    guard let id = loaded else {
      check("extension-debugger-reported", false, "fixture not loaded")
      return
    }
    // What the extension heard, from its page's hash.
    func heard(_ h: any BrowserHandle) async -> [String: String] {
      let raw = (await eval(h, "location.hash.slice(1)") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      var out: [String: String] = [:]
      for pair in raw.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
      }
      return out
    }
    let other = harness.newTab(url: fixture("basic.html?debugger-other"), select: false)
    _ = await waitLoaded(other.handle)
    let page = harness.newTab(url: fixture("basic.html?debugger-target"))
    _ = await waitLoaded(page.handle)
    let attached = await waitUntil(8) { attaches.contains { $0.extensionID == id } }
    let first = attaches.first { $0.extensionID == id }
    var said = [String: String]()
    _ = await waitUntilAsync(5) { said = await heard(page.handle); return said["other"] != nil }
    check("extension-debugger-reported",
          attached && first?.browser == page.handle.id && first?.name == "Dew E2E Debugger" && first?.targetKind == "page"
            && said["attached"] == "ok",
          "first=\(first.map { "\($0.id) \($0.targetKind) browser \(String(describing: $0.browser)) name \($0.name)" } ?? "none") "
            + "page=\(page.handle.id) heard=\(said)")
    // Another page (open, `debugger-other`) through the session: listed and refused, else its marker would miss that
    // page. "none listed" fails: the probe never reached it, so it proves nothing.
    check("extension-debugger-no-other-page", said["other"]?.hasPrefix("refused") == true,
          "other=\(said["other"] ?? "nil") attaches=\(attaches.map { "\($0.id):\(String(describing: $0.browser))" })")
    guard let first else { return }
    // Dew's Stop: Chrome's cancel; its end is reported; the extension's try again is refused.
    refuse = true
    let before = attaches.count
    let ended = ext.detachDebugger(first.id)
    let reportedGone = await waitUntil(5) { detaches.contains(first.id) }
    let retried = await waitUntil(5) { attaches.count > before }
    _ = await waitUntilAsync(5) { said = await heard(page.handle); return said["retry"] != nil }
    check("extension-debugger-stopped",
          ended && reportedGone && said["detached"] == "canceled_by_user" && retried && said["retry"] != "ok" && said["retry"] != nil,
          "detach=\(ended) reported=\(reportedGone) retried=\(retried) heard=\(said) detaches=\(detaches)")
    check("extension-debugger-gone-twice", !ext.detachDebugger(first.id), "a second detach of the same session")
    // Let through again: a fresh load attaches and is reported.
    refuse = false
    let count = attaches.count
    page.handle.load(fixture("basic.html?debugger-target&again"))
    let again = await waitUntil(8) { attaches.count > count }
    let second = attaches.last
    check("extension-debugger-resumed", again && second?.extensionID == id && second?.browser == page.handle.id && second?.id != first.id,
          "again=\(again) second=\(second.map { "\($0.id) browser \(String(describing: $0.browser))" } ?? "none")")
    // The page closes: the session's end is reported.
    if let second {
      harness.closeTab(page)
      let closed = await waitUntil(5) { detaches.contains(second.id) }
      check("extension-debugger-detached-on-close", closed, "detaches=\(detaches)")
    } else {
      harness.closeTab(page)
    }
    harness.closeTab(other)
    try? await ext.setEnabled(id, enabled: false)
  }

  /// Asks the probe's service worker (via its content script) for tabs.query results, from inside `tab`.
  func probeFromPage(_ h: any BrowserHandle) async -> [String: Any]? {
    _ = await eval(h, "document.documentElement.removeAttribute('data-dewprobe-probe'); window.postMessage({type: 'dewprobe-request', what: 'probe'}, '*'); true")
    var raw: String?
    let deadline = Date().addingTimeInterval(6)
    while Date() < deadline {
      raw = await eval(h, "document.documentElement.getAttribute('data-dewprobe-probe')")
      if let r = raw, r != "null", r != "nil" { break }
      await sleepSeconds(0.1)
    }
    guard let r = raw, let outer = try? JSONSerialization.jsonObject(with: Data(r.utf8), options: .fragmentsAllowed) as? String,
          let obj = try? JSONSerialization.jsonObject(with: Data(outer.utf8)) as? [String: Any] else { return nil }
    return obj
  }

  /// URL of the extension API's `tabs.query({active, lastFocusedWindow})` result. Chrome's tab ids are SessionIDs,
  /// not our BrowserIDs, so tabs are told apart by URL.
  /// What the probe's content script published on the page as `data-dewprobe-<name>` (nil until it has).
  func probePublished(_ h: any BrowserHandle, _ name: String, timeout: TimeInterval = 8) async -> [String: Any]? {
    let attribute = "data-dewprobe-\(name)"
    _ = await evalWait(h, "!!document.documentElement.getAttribute('\(attribute)')", equals: "true", timeout: timeout)
    guard let raw = await eval(h, "document.documentElement.getAttribute('\(attribute)')"),
          let outer = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String,
          let obj = try? JSONSerialization.jsonObject(with: Data(outer.utf8)) as? [String: Any] else { return nil }
    return obj
  }

  /// Asks the probe's content script on `h` for `what` (cs.js's `dewprobe-request`), clearing `name`'s last answer first.
  func probeRequest(_ h: any BrowserHandle, _ what: String, url: String? = nil, tabId: Int? = nil, answer name: String) async -> [String: Any]? {
    var fields = "type: 'dewprobe-request', what: \(jsString(what))"
    if let url { fields += ", url: \(jsString(url))" }
    if let tabId { fields += ", tabId: \(tabId)" }
    _ = await eval(h, "document.documentElement.removeAttribute('data-dewprobe-\(name)'); window.postMessage({\(fields)}, '*'); true")
    return await probePublished(h, name)
  }

  /// With Chromium patch 0052, an extension allowed in incognito sees a private page as Chrome's sees an Incognito tab:
  /// its tabs API lists the page and reaches it by id (tabs.sendMessage, scripting), and a tab it
  /// opens from there, from its service worker or its popup, is made in the page's off-the-record context (`context`,
  /// the page's own) with an id that stays live, so the extension can follow and message it (Dashlane's security
  /// check). The probe must be allowed in incognito and its content script running on `page`.
  func checkExtensionSeesPrivatePage(_ probeID: String, page: HarnessTab, context: String,
                                     label: String = "incognito-extension") async {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    guard patches.contains(where: { $0.contains("extensions-see-private-pages") }) else {
      notes.append("profiles: engine without Chromium patch 0052: an extension's tabs API on a private page isn't checked")
      return
    }
    // The page's own context, by its id (a separate profile's private page names that profile as its parent too).
    func mine(_ kind: ProfileKind?) -> Bool {
      if case .incognito(let id, _)? = kind { return id == context }
      return false
    }
    // The tabs API: the page is listed, and messages and scripts reach it by its id.
    let p = await probeFromPage(page.handle)
    let tabId = (p?["sender"] as? [String: Any])?["tabId"] as? Int
    let listed = (p?["all"] as? [[String: Any]] ?? []).contains { $0["id"] as? Int == tabId && ($0["url"] as? String)?.contains("inc=ext") == true }
    let pong = ((p?["sendToTab"] as? [String: Any])?["pong"] as? String) ?? "\(p?["sendToTab"] ?? "nil")"
    let exec = p?["exec"] as? [Any]
    check("\(label)-tabs-api-reaches-private-page",
          (tabId ?? -1) >= 0 && listed && pong.contains("inc=ext") && exec?.isEmpty == false,
          "tabId=\(tabId.map(String.init) ?? "nil") listed=\(listed) sendMessage=\(pong.prefix(160)) scripting=\(p?["exec"] ?? "nil")")

    // A tab its service worker opens while the private page is Chrome's current window: in the page's context, live.
    page.handle.activate()
    await sleepSeconds(0.3)
    var before = harness.unparented.count
    let swURL = fixture("basic.html?inc=swcreated").absoluteString
    let sw = await probeRequest(page.handle, "open-tab", url: swURL, answer: "opentab")
    let swID = sw?["tabId"] as? Int
    _ = await waitUntil(8) { self.harness.unparented.count > before }
    let swMade = harness.unparented.count > before ? harness.unparented.last : nil
    let swLive = swID != nil ? await probeRequest(page.handle, "tab-url", tabId: swID, answer: "taburl") : nil
    let swLiveURL = (swLive?["url"] as? String ?? "") + (swLive?["pendingUrl"] as? String ?? "")
    check("\(label)-worker-tab-in-private-page",
          mine(swMade?.profile) && swLiveURL.contains("inc=swcreated"),
          "answer=\(sw ?? [:]) made=\(swMade.map { "\($0.profile)" } ?? "none") tabs.get=\(swLive ?? [:])")
    swMade?.close(force: true)

    // A tab its popup opens on the private page ("Launch site"): there too, not in the shared profile.
    _ = await probeRequest(page.handle, "popup-open-tab", url: fixture("basic.html?inc=popupcreated").absoluteString, answer: "popupopentab")
    before = harness.unparented.count
    var popupDetail = "no popup"
    var popupMade: (any BrowserHandle)?
    var popupLiveURL = ""
    if let popup = try? await engine.extensions.openAction(probeID, for: page.handle, presentation: .hosted) {
      let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
      pw.isReleasedWhenClosed = false
      popup.view.frame = pw.contentView!.bounds
      pw.contentView!.addSubview(popup.view)
      pw.orderFront(nil)
      popup.setVisible(true)
      _ = await evalWait(page.handle, "(JSON.parse(document.documentElement.getAttribute('data-dewprobe-popup') || 'null') || {}).created !== undefined", equals: "true", timeout: 10)
      let result = await probePublished(page.handle, "popup", timeout: 1)
      let created = result?["created"] as? [String: Any]
      _ = await waitUntil(8) { self.harness.unparented.count > before }
      popupMade = harness.unparented.count > before ? harness.unparented.last : nil
      if let id = created?["id"] as? Int {
        let live = await probeRequest(page.handle, "tab-url", tabId: id, answer: "taburl")
        popupLiveURL = (live?["url"] as? String ?? "") + (live?["pendingUrl"] as? String ?? "")
      }
      popupDetail = "created=\(created ?? [:]) made=\(popupMade.map { "\($0.profile)" } ?? "none") tabs.get=\(popupLiveURL)"
      popup.close(force: true)
      pw.orderOut(nil)
    }
    check("\(label)-popup-tab-in-private-page",
          mine(popupMade?.profile) && popupLiveURL.contains("inc=popupcreated"), popupDetail)
    popupMade?.close(force: true)
  }

  func lastFocusedTabURL(_ probe: [String: Any]?) -> String? {
    ((probe?["lastFocused"] as? [[String: Any]])?.first?["url"] as? String)
  }

  func suiteExtensions() async {
    let ext = engine.extensions
    var changes = 0
    ext.onChange = { changes += 1 }
    // Install (load unpacked) the E2E probe extension through the engine.
    let t0 = Date()
    var probeID: String?
    do { probeID = try await ext.loadUnpacked(at: probeExtensionURL) } catch { notes.append("loadUnpacked error: \(error)") }
    metrics["ext.loadUnpackedMs"] = Date().timeIntervalSince(t0) * 1000
    let info = ext.installed.first { $0.id == probeID }
    check("load-unpacked-and-list", probeID != nil && info != nil && info?.name == "Dew E2E Probe" && info?.isEnabled == true && info?.isUnpacked == true,
          "id=\(probeID ?? "nil") installed=\(ext.installed.map { "\($0.name)@\($0.version) en=\($0.isEnabled)" })")
    check("extension-icon-and-popup", (info?.iconPNG?.count ?? 0) > 100 && info?.hasPopup == true, "icon=\(info?.iconPNG?.count ?? 0) bytes hasPopup=\(String(describing: info?.hasPopup))")
    check("on-change-fired", changes >= 1, "changes=\(changes)")
    await passwordSavingControllerChecks()
    await extensionDebuggerChecks()
    await chromeSignInCountChecks()
    guard let probeID else { return }
    await extensionProcessesChecks(probeID)

    // dew://extensions is Chromium's extension management page: loaded as chrome://extensions, reported as Dew's.
    let manager = harness.newTab(url: URL(string: "dew://extensions/?id=\(probeID)")!)
    _ = await waitLoaded(manager.handle)
    let managerShown = await evalWait(manager.handle, "location.href.startsWith('chrome://extensions') && !!document.querySelector('extensions-manager')",
                                      equals: "true", timeout: 8)
    let managerURL = manager.handle.state.url?.absoluteString ?? "nil"
    check("dew-extensions-page", managerShown == "true" && managerURL == "dew://extensions/?id=\(probeID)", "shown=\(managerShown ?? "nil") url=\(managerURL)")
    harness.closeTab(manager)

    // The Web Store's "Add to Chrome" / "Remove from Chrome" read "Add to Dew" / "Remove from Dew" (the engine's
    // store script, run here on a fixture page: tests never open the real store), also for a button added later.
    let store = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(store.handle)
    _ = await eval(store.handle, """
      document.body.insertAdjacentHTML('beforeend', '<button id="add"><span jsname="a">Add to Chrome</span></button>' +
        '<button id="other"><span jsname="b">Install Chrome</span></button>'); 1
      """)
    _ = await eval(store.handle, DewEngineBootstrap.webStoreLabelScript)
    _ = await eval(store.handle, """
      document.body.insertAdjacentHTML('beforeend', '<button id="remove"><span jsname="c">Remove from Chrome</span></button>'); 1
      """)
    let labels = await evalWait(store.handle, "['add', 'remove', 'other'].map(id => document.getElementById(id).innerText.trim()).join('|')",
                                equals: "\"Add to Dew|Remove from Dew|Install Chrome\"", timeout: 3)
    check("webstore-labels-say-dew", labels == "\"Add to Dew|Remove from Dew|Install Chrome\"", "labels=\(labels ?? "nil")")
    // Other languages, in the store's own markup (as measured 2026-11-03): in the item's header the button naming Chrome
    // says Dew ("Zu Chrome hinzufügen", then "Aus Chrome entfernen" in the same span; French "Google Chrome" with a
    // no-break space); a "ChromeOS" button there is neither renamed nor a second candidate. The "Switch to Chrome?" card
    // and the "Install Chrome" banner (its button's jslog) are hidden, their text untouched; "Teilen", the description
    // and "ChromeOS" stay.
    _ = await eval(store.handle, """
      document.body.innerHTML = '<div id="view1"><header><a>Store</a><div role="dialog" aria-labelledby="promo-header" id="card"><h2 id="promo-header">Zu Chrome wechseln?</h2><button>Nein danke</button></div></header>' +
        '<main><div><section><div id="banner-box"><div id="banner"><div><div><button jslog="276336; track:click" id="nag"><span jsname="a">Chrome installieren</span></button></div></div><div>Zu Chrome wechseln</div></div></div>' +
        '<section><div><div><h1>uBlock Origin Lite</h1></div><div><button><span jsname="b">Teilen</span></button><button id="os-h">ChromeOS</button></div></div>' +
        '<div><div><button id="add"><span jsname="c">Zu Chrome hinzufügen</span></button></div></div></section></section>' +
        '<section><p id="desc">Läuft mit Google Chrome und ChromeOS.</p><button id="os">ChromeOS</button></section></div></main></div>'; 1
      """)
    _ = await eval(store.handle, "document.querySelector('#add span').textContent = 'Aus Chrome entfernen'; 1")
    let localized = """
      [document.getElementById('add').textContent, document.querySelector('main h1').parentElement.parentElement.querySelector('button').textContent,
       document.getElementById('os-h').textContent, document.getElementById('nag').textContent, document.getElementById('desc').textContent,
       document.getElementById('os').textContent, getComputedStyle(document.getElementById('card')).display,
       getComputedStyle(document.getElementById('banner-box')).display].join('|')
      """
    let deWant = "\"Aus Dew entfernen|Teilen|ChromeOS|Chrome installieren|Läuft mit Google Chrome und ChromeOS.|ChromeOS|none|none\""
    let de = await evalWait(store.handle, localized, equals: deWant, timeout: 3)
    _ = await eval(store.handle, "document.querySelector('#add span').textContent = 'Ajouter à Google\\u00a0Chrome'; 1")
    let fr = await evalWait(store.handle, "document.getElementById('add').textContent", equals: "\"Ajouter à Dew\"", timeout: 3)
    check("webstore-labels-any-language", de == deWant && fr == "\"Ajouter à Dew\"", "de=\(de ?? "nil") fr=\(fr ?? "nil")")
    // Another item without a reload, as the store does it (measured 2026-11-03): the new item's view is added hidden
    // (`aria-hidden`), then the old view gets `aria-hidden` and the new one loses it, `display: none` coming only after a
    // transition. Only those attribute changes happen here, so the new view's button is renamed only if the script looks
    // again when `aria-hidden` changes. Its banner is handled too, and an English label added after the item's button
    // was found is still renamed.
    _ = await eval(store.handle, """
      document.body.insertAdjacentHTML('beforeend', '<div id="view2" aria-hidden="true"><main><div><section><div id="banner2-box"><div><div><div><button jslog="276336; track:click" id="nag2"><span>Chrome installieren</span></button></div></div><div>Zu Chrome wechseln</div></div></div>' +
        '<section><div><div><h1>uBlock Origin Scope</h1></div></div><div><div><button id="add2"><span>Zu Chrome hinzufügen</span></button></div></div></section></section></main></div>'); 1
      """)
    let before = await eval(store.handle, "document.getElementById('add2').textContent")
    _ = await eval(store.handle, "document.getElementById('view1').setAttribute('aria-hidden', 'true'); document.getElementById('view2').removeAttribute('aria-hidden'); 1")
    let moved = await evalWait(store.handle, "document.getElementById('add2').textContent", equals: "\"Zu Dew hinzufügen\"", timeout: 3)
    _ = await eval(store.handle, "document.querySelector('#view2 main').insertAdjacentHTML('beforeend', '<button id=\"late\">Add to Chrome</button>'); 1")
    let nextWant = "\"Add to Dew|none\""
    let next = await evalWait(store.handle, """
      [document.getElementById('late').textContent, getComputedStyle(document.getElementById('banner2-box')).display].join('|')
      """, equals: nextWant, timeout: 3)
    check("webstore-labels-next-item", before == "\"Zu Chrome hinzufügen\"" && moved == "\"Zu Dew hinzufügen\"" && next == nextWant,
          "hidden=\(before ?? "nil") shown=\(moved ?? "nil") late|banner=\(next ?? "nil")")
    // Markup variants: two buttons naming Chrome in the header (unsure which is the item's) rename neither; with no title
    // only the exact English labels change; a header without a section is the title's grandparent. Either way a
    // change degrades to "… Chrome", no other button renamed.
    _ = await eval(store.handle, """
      document.body.innerHTML = '<main><section><h1>Item</h1><button id="a"><span>Zu Chrome hinzufügen</span></button><button id="b"><span>Chrome installieren</span></button></section></main>'; 1
      """)
    _ = await eval(store.handle, """
      document.body.insertAdjacentHTML('beforeend', '<div><button id="c">Add to Chrome</button><button id="d">Zu Chrome hinzufügen</button><button id="e">Try Chrome Enterprise</button></div>'); 1
      """)
    let twoWant = "\"Zu Chrome hinzufügen|Chrome installieren|Add to Dew|Zu Chrome hinzufügen|Try Chrome Enterprise\""
    let two = await evalWait(store.handle, "['a', 'b', 'c', 'd', 'e'].map(id => document.getElementById(id).textContent).join('|')", equals: twoWant, timeout: 3)
    _ = await eval(store.handle, """
      document.body.innerHTML = '<main><div><button id="f">Zu Chrome hinzufügen</button><button id="g">Add to Chrome</button></div></main>'; 1
      """)
    let untitledWant = "\"Zu Chrome hinzufügen|Add to Dew\""
    let untitled = await evalWait(store.handle, "['f', 'g'].map(id => document.getElementById(id).textContent).join('|')", equals: untitledWant, timeout: 3)
    _ = await eval(store.handle, """
      document.body.innerHTML = '<main><div><div><h1>Item</h1></div><button id="h">Zu Chrome hinzufügen</button></div></main>'; 1
      """)
    let grandparent = await evalWait(store.handle, "document.getElementById('h').textContent", equals: "\"Zu Dew hinzufügen\"", timeout: 3)
    check("webstore-labels-markup-variant", two == twoWant && untitled == untitledWant && grandparent == "\"Zu Dew hinzufügen\"",
          "two=\(two ?? "nil") untitled=\(untitled ?? "nil") grandparent=\(grandparent ?? "nil")")
    // The banner's box is hidden only while it holds that one button and a line of text, and no title: a box that
    // also holds the item's title, other buttons and text, a lot of text, or another button stays.
    _ = await eval(store.handle, """
      document.body.innerHTML = '<main><div id="t1"><div><div><button jslog="276336; x">Chrome installieren</button></div></div><h1>Item</h1></div></main>' +
        '<main><div id="t2"><div><div><button jslog="276336; x">Install Chrome</button></div></div><p>' + 'Works with Chrome. '.repeat(20) + '</p><button>Next</button></div></main>' +
        '<main><div id="t3"><div><div><button jslog="276336; x">Install Chrome</button></div></div><p>' + 'Works with Chrome. '.repeat(20) + '</p></div></main>' +
        '<main><div id="t4"><div><div><button jslog="276336; x">Install Chrome</button></div></div><button>Next</button></div></main>'; 1
      """)
    let keptWant = "\"block|block|block|block\""
    let kept = await evalWait(store.handle, "['t1', 't2', 't3', 't4'].map(id => getComputedStyle(document.getElementById(id)).display).join('|')", equals: keptWant, timeout: 3)
    check("webstore-nags-hidden-safely", kept == keptWant, "displays=\(kept ?? "nil")")
    // The "Switch to Chrome?" card shows on every page of the store, not only an item's (home, search, categories):
    // the style rule hides it as it's added, also while empty and once its text arrives; a card in that spot that holds a
    // title, or names only the store ("Chrome Web Store"), shows. Today it is a Google bar callout (measured 2026-11-18):
    // `<div style="position: absolute; …"><iframe name="callout" src="about:blank">` in the bar's header, the card written
    // into the frame. Hidden as it's added, empty or not, in the header or not, and with its heading an `h1` (the frame's
    // own heading, not store content); one whose frame doesn't name Chrome (its text arriving later) or names only the
    // store shows; scripts and styles in the frame aren't its text; another frame naming Chrome is left alone. A
    // `promo-header` dialog outside the header is the store's own, left alone.
    _ = await eval(store.handle, """
      document.body.innerHTML = '<header><div role="dialog" aria-labelledby="promo-header" id="c1"><h2 id="promo-header">Switch to Chrome?</h2><p>Google recommends using Chrome when using extensions and themes.</p><button>No thanks</button></div></header>' +
        '<div role="dialog" aria-labelledby="promo-header" id="c6"><h2 id="promo-header">Works with Chrome</h2></div>' +
        '<main><h2>Discover</h2><button id="home-b">Install Chrome</button></main>'; 1
      """)
    _ = await eval(store.handle, """
      document.body.insertAdjacentHTML('beforeend', '<header><div role="dialog" aria-labelledby="promo-header" id="c2"></div></header>' +
        '<header><div role="dialog" aria-labelledby="promo-header" id="c3"><h2 id="promo-header">New in the store</h2></div></header>' +
        '<header><div role="dialog" aria-labelledby="promo-header" id="c4"><h1 id="promo-header">Switch to Chrome?</h1></div></header>' +
        '<header><div role="dialog" aria-labelledby="promo-header" id="c5"><h2 id="promo-header">Welcome to the new Chrome Web Store</h2></div></header>' +
        '<header id="gb" role="banner"><div><div id="w1" style="position: absolute; top: 0; right: 0; width: 370px; height: 186px"><iframe name="callout" src="about:blank" role="presentation"></iframe></div></div></header>' +
        ['w2', 'w3', 'w4', 'w5', 'w7'].map(id => '<div id="' + id + '" style="position: absolute"><iframe name="callout" src="about:blank"></iframe></div>').join('') +
        '<div id="w6"><iframe name="other" src="about:blank"></iframe></div>'); 1
      """)
    let calloutDisplays = "['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7'].map(id => getComputedStyle(document.getElementById(id)).display).join('|')"
    let emptyWant = "\"none|none|none|none|none|block|none\""
    let empty = await evalWait(store.handle, calloutDisplays, equals: emptyWant, timeout: 3)
    _ = await eval(store.handle, """
      (() => { const body = id => document.querySelector('#' + id + ' iframe').contentDocument.body;
        const card = '<div role="dialog" aria-labelledby="t"><h2 id="t">Switch to Chrome?</h2><p>Google recommends using Chrome when using extensions and themes.</p><button>No thanks</button><button>Yes</button></div>';
        body('w1').innerHTML = card; body('w2').innerHTML = card;
        body('w3').innerHTML = '<div role="dialog"><h2>Your Google Account, your way</h2><button>Got it</button></div>';
        body('w4').innerHTML = '<div role="dialog"><h2>Welcome to the new Chrome Web Store</h2></div>';
        body('w5').innerHTML = '<style>.x { color: red }</style><script>var tip = 1</script>';
        body('w6').innerHTML = card;
        body('w7').innerHTML = '<div role="dialog"><h1>Switch to Chrome?</h1><button>No thanks</button></div>'; return 1; })()
      """)
    _ = await eval(store.handle, "document.getElementById('c2').innerHTML = '<h2 id=\"promo-header\">Switch to Chrome?</h2>'; 1")
    let cardsWant = "\"none|none|block|block|block|block|Install Chrome|none|none|block|block|none|block|none\""
    let cards = await evalWait(store.handle, """
      [...['c1', 'c2', 'c3', 'c4', 'c5', 'c6'].map(id => getComputedStyle(document.getElementById(id)).display), document.getElementById('home-b').textContent,
       \(calloutDisplays)].join('|')
      """, equals: cardsWant, timeout: 3)
    check("webstore-card-hidden-everywhere", cards == cardsWant && empty == emptyWant, "cards=\(cards ?? "nil") empty=\(empty ?? "nil")")
    harness.closeTab(store)

    // Content script + SW round-trip.
    let a = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(a.handle)
    let cs = await evalWait(a.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 6)
    check("content-script-runs", cs == "\"cs-ran\"", "attr=\(cs ?? "nil")")
    let resp = await evalWait(a.handle, "!!document.documentElement.getAttribute('data-dewprobe-resp')", equals: "true", timeout: 6)
    check("runtime-messaging", resp == "true", "resp=\(resp ?? "nil")")

    // After activate(), the SW's tabs.query({active, lastFocusedWindow}) returns the shown tab.
    let b = harness.newTab(url: fixture("basic2.html"))
    _ = await waitLoaded(b.handle)
    _ = await evalWait(b.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 6)
    var r1: [String] = []
    var r1ok = true
    for (tab, other) in [(a, b), (b, a), (a, b)] {
      harness.selectTab(tab)
      await sleepSeconds(0.2)
      var p = await probeFromPage(tab.handle)
      if lastFocusedTabURL(p) == nil { await sleepSeconds(0.3); p = await probeFromPage(tab.handle) }
      let got = lastFocusedTabURL(p)
      r1.append("shown=\(tab.handle.state.url?.lastPathComponent ?? "?") lastFocused=\(got.map { URL(string: $0)?.lastPathComponent ?? $0 } ?? "nil") other=\(other.handle.state.url?.lastPathComponent ?? "?")")
      if got == nil || got != tab.handle.state.url?.absoluteString { r1ok = false }
    }
    let ghostKeys = DewEngineBootstrap.diagnostics(engine)["unintendedGhostKeyCount"] as? Int ?? -1
    check("lastFocused-follows-activate", r1ok, r1.joined(separator: "; "))
    check("no-ghost-key", ghostKeys == 0, "unintendedGhostKeyCount=\(ghostKeys) keyWindow=\(NSApp.keyWindow?.className ?? "nil")")

    // Hosted action popup: tabs.query({active, currentWindow}) resolves to the target tab; content sizes itself.
    harness.selectTab(a)
    var popupHandle: (any BrowserHandle)?
    do { popupHandle = try await ext.openAction(probeID, for: a.handle, presentation: .hosted) } catch { notes.append("openAction error: \(error)") }
    if let p = popupHandle {
      let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
      pw.isReleasedWhenClosed = false
      pw.title = "Extension popup"
      p.view.frame = pw.contentView!.bounds
      p.view.autoresizingMask = [.width, .height]
      pw.contentView!.addSubview(p.view)
      pw.orderFront(nil)
      p.setVisible(true)
      let popupAttr = await evalWait(a.handle, "!!document.documentElement.getAttribute('data-dewprobe-popup')", equals: "true", timeout: 8)
      let popupJSON = await eval(a.handle, "document.documentElement.getAttribute('data-dewprobe-popup')")
      var curURL: String?, winType: String?
      if let s = popupJSON, let outer = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed) as? String,
         let obj = try? JSONSerialization.jsonObject(with: Data(outer.utf8)) as? [String: Any] {
        curURL = (obj["cur"] as? [[String: Any]])?.first?["url"] as? String
        winType = (obj["currentWindow"] as? [String: Any])?["type"] as? String
      }
      let shimDiag = await eval(p, "(async () => { let lf; try { const w = await chrome.windows.getLastFocused({windowTypes: ['normal', 'popup']}); lf = w.id + ':' + w.type; } catch (e) { lf = 'ERR ' + e.message; } const all = await chrome.windows.getAll({populate: true, windowTypes: ['normal', 'popup']}); return JSON.stringify({shim: !!(chrome.tabs && chrome.tabs.__dewShim), lf, all: all.map(w => w.id + ':' + w.type + ':' + w.focused + ':' + (w.tabs || []).map(t => t.url.split('/').pop()).join('+'))}); })()")
      check("hosted-popup-active-tab-shim", popupAttr == "true" && curURL == a.handle.state.url?.absoluteString && winType != nil,
            "cur=\(curURL ?? "nil") window=\(winType ?? "nil") target=\(a.handle.state.url?.absoluteString ?? "nil") diag=\(shimDiag ?? "nil") raw=\(popupJSON ?? "nil")")
      let sized = await waitUntil(4) { p.state.preferredContentSize != nil }
      check("hosted-popup-preferred-size", sized, "size=\(String(describing: p.state.preferredContentSize))")
      _ = capture("popup", window: pw)

      // Browser created by the extension (chrome.tabs.create) → adopted as an unparented Dew browser.
      // Chrome shows its own tabbed window for it (makeKeyAndOrderFront) before the engine adopts it; a sampler records
      // whether that window is ever visible with alpha > 0, accepts mouse events, or takes key from the host window.
      let before = harness.unparented.count
      let sampler = ForeignWindowSampler(exclude: [pw, harness.window])
      sampler.start()
      _ = await eval(p, "chrome.tabs.create({url: '\(fixture("basic2.html").absoluteString)'}).then(t => t.id)")
      let adopted = await waitUntil(8) { self.harness.unparented.count > before }
      if adopted, let u = harness.unparented.last {
        _ = await waitLoaded(u)
        // Reparenting finishes shortly after Chrome shows its window (bounded wait; not a single read).
        let reparented = await waitUntil(3) { (DewEngineBootstrap.diagnostics(u)["reparented"] as? Bool) == true }
        await sleepSeconds(0.3)
        sampler.stop()
        let ud = DewEngineBootstrap.diagnostics(u)
        let stray = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidget") && $0 !== pw }
        check("tabs-create-adopted", u.state.url?.lastPathComponent == "basic2.html" && reparented && stray.isEmpty,
              "url=\(u.state.url?.absoluteString ?? "nil") reparented=\(reparented) after \(ud["reparentMs"] ?? "?") ms stray=\(stray.map { $0.className })")
        check("tabs-create-no-flash-or-key-steal", sampler.problems.isEmpty,
              sampler.problems.isEmpty ? "samples=\(sampler.samples), foreign window never visible with alpha>0 / mouse-enabled / key" : sampler.problems.prefix(6).joined(separator: "; "))
        let paint = await waitPixel(u, x: 600, y: 300, timeout: 4) { self.isGreen($0) }
        check("tabs-create-renders", paint != nil, "paint=\(paint ?? -1)")
        // A page the engine didn't make has no creation-time protected playback watch: its documents start with the
        // media keeper, and the watch reaches them afterwards ("dew.drmwatch", at frame attach or when it's turned on).
        // Web Audio and EME must still work: the full observer wrapped over the keeper called it back without end
        // (Cloudflare Turnstile failed with 600010 in Dashlane's security-check tab, 27 Nov). The probes wait for the
        // watch to reach the page: its createMediaKeys wrapper goes in. (Its requestMediaKeySystemAccess one doesn't with
        // the engine's native Blink hook, which reports those outcomes itself.)
        _ = await eval(u, "(() => { window.__dewCmk = window.MediaKeySystemAccess && MediaKeySystemAccess.prototype.createMediaKeys; return 1; })()")
        harness.engine.setProtectedPlaybackWatch(true)
        let watched = await evalWait(u, "typeof window.__dewCmk === 'function' && MediaKeySystemAccess.prototype.createMediaKeys !== window.__dewCmk", equals: "true", timeout: 4)
        let webAudio = await eval(u, "(async () => { try { const ac = new OfflineAudioContext(1, 441, 44100); const o = ac.createOscillator(); o.connect(ac.destination); o.start(0); await ac.startRendering(); return 'ok'; } catch (e) { return String(e); } })()")
        let eme = await eval(u, "(async () => { try { const a = await navigator.requestMediaKeySystemAccess('org.w3.clearkey', [{ initDataTypes: ['webm'], videoCapabilities: [{ contentType: 'video/webm; codecs=\"vp8\"' }] }]); const keys = await a.createMediaKeys(); keys.createSession(); return 'ok'; } catch (e) { return String(e); } })()")
        harness.engine.setProtectedPlaybackWatch(false)
        check("tabs-create-media-after-drm-watch", watched == "true" && webAudio == "\"ok\"" && eme == "\"ok\"",
              "watched=\(watched ?? "nil") webAudio=\(webAudio ?? "nil") eme=\(eme ?? "nil")")
      } else {
        sampler.stop()
        check("tabs-create-adopted", false, "no didCreateUnparentedBrowser")
      }

      // What extensions ask of Chrome's toolbar popup. Checker Plus for Gmail: the current window looks like a popup
      // (Dew's page windows are toolbar-less), so it asks for the last focused normal one: the page's, as a normal one.
      let normalWindow = await eval(p, """
        (async () => { const [t] = await chrome.tabs.query({active: true, currentWindow: true}); \
        try { const c = await chrome.windows.getCurrent(); const w = await chrome.windows.getLastFocused({windowTypes: ['normal']}); \
        const any = await chrome.windows.getCurrent({windowTypes: []}); \
        return c.type === 'normal' && w.id === t.windowId && w.type === 'normal' && any.id === t.windowId && any.type === 'normal' ? 'ok' : JSON.stringify({c, w, t: t.windowId, any}); } \
        catch (e) { return 'ERR ' + e.message; } })()
        """)
      check("hosted-popup-normal-window", normalWindow == "\"ok\"", normalWindow ?? "nil")
      // A tab with the page as its opener (Tampermonkey's): opened, where Chrome refused it ("Tab opener must be in the
      // same window").
      var openerBefore = harness.unparented.count
      let opener = await eval(p, """
        (async () => { const [t] = await chrome.tabs.query({active: true, currentWindow: true}); \
        try { await chrome.tabs.create({url: \(jsString(fixture("basic2.html?opener=1").absoluteString)), openerTabId: t.id}); return 'ok'; } \
        catch (e) { return 'ERR ' + e.message; } })()
        """, gesture: true)
      let openerMade = await waitUntil(8) { self.harness.unparented.count > openerBefore }
      check("hosted-popup-tab-with-opener", opener == "\"ok\"" && openerMade, "create=\(opener ?? "nil") delivered=\(openerMade)")
      if openerMade { harness.unparented.last?.close(force: true) }
      // A tab Chrome refuses still tells a callback caller, as Chrome's own tabs.create does (chrome.runtime.lastError).
      let refused = await eval(p, """
        new Promise(r => chrome.tabs.create({url: \(jsString(fixture("basic2.html?refused=1").absoluteString)), openerTabId: 2147483646}, \
        t => r(chrome.runtime.lastError ? 'ok' : 'no lastError: ' + JSON.stringify(t))))
        """, gesture: true)
      check("hosted-popup-create-callback-error", refused == "\"ok\"", refused ?? "nil")
      // Right after an install the engine drops Chrome's post-install New Tab page. A website the popup opens then is
      // the person's, even one still loading when the engine looks (it had no address yet, and was closed as that page).
      DewEngineBootstrap.suppressPostInstallTabs(engine, seconds: 10)
      openerBefore = harness.unparented.count
      _ = await eval(p, "chrome.tabs.create({url: \(jsString(fixture("slow?ms=1500").absoluteString))}).then(t => t.id)", gesture: true)
      let slowMade = await waitUntil(5) { self.harness.unparented.count > openerBefore }
      DewEngineBootstrap.suppressPostInstallTabs(engine, seconds: 0)
      check("hosted-popup-slow-tab-after-install", slowMade, "delivered to the app: \(slowMade) (closed as Chrome's post-install tab when not)")
      if slowMade { harness.unparented.last?.close(force: true) }
      p.close(force: true)
      pw.orderOut(nil)
    } else {
      check("hosted-popup-active-tab-shim", false, "openAction returned nil")
    }

    // Action state (manifest defaults).
    let state = ext.actionState(probeID, for: a.handle)
    check("action-state", state?.title == "Dew E2E Probe" && state?.hasPopup == true && (state?.iconPNG?.count ?? 0) > 50, "\(String(describing: state))")

    // .native is refused (triggerAction crashes without a toolbar extensions container).
    var nativeRefused = false
    do { _ = try await ext.openAction(probeID, for: a.handle, presentation: .native(anchorInScreen: .zero)) } catch { nativeRefused = true }
    check("native-popup-refused", nativeRefused, "")

    // Disable / enable / uninstall.
    let c0 = changes
    try? await ext.setEnabled(probeID, enabled: false)
    let disabled = ext.installed.first { $0.id == probeID }?.isEnabled == false
    try? await ext.setEnabled(probeID, enabled: true)
    let enabled = ext.installed.first { $0.id == probeID }?.isEnabled == true
    check("disable-enable", disabled && enabled && changes > c0, "disabled=\(disabled) enabled=\(enabled) changes=\(changes - c0)")
    // Chrome confirms a removal from its WebUI: with patch 0032 it asks Dew, which expected it, and makes no dialog.
    // Without the patch Chrome's own dialog asks, and a person answers it.
    guard DewEngineBootstrap.asksExtensionPrompts else {
      envBlocked("uninstall", "engine without patch 0032: Chrome's own dialog asks, and a person answers it")
      ext.onChange = nil
      return
    }
    var uninstallError = ""
    let madeBefore = DewEngineBootstrap.viewsDialogWindowsMade
    do { try await ext.uninstall(probeID) } catch { uninstallError = "\(error)" }
    let gone = await waitUntil(4) { !ext.installed.contains { $0.id == probeID } }
    check("uninstall", gone, "installed=\(ext.installed.map(\.id)) error=\(uninstallError)")
    let madeRemoving = DewEngineBootstrap.viewsDialogWindowsMade - madeBefore
    let watcher = DewEngineBootstrap.viewsDialogWatcherInstalled  // without it, 0 means nothing
    metrics["extensions.uninstallChromeDialogWindowsMade"] = Double(madeRemoving)
    check("uninstall-no-chrome-dialog-made", watcher && madeRemoving == 0, "Chrome Views dialog windows made: \(madeRemoving) (counted: \(watcher))")
    ext.onChange = nil
  }

  // MARK: worlds (Dew scripts live in each frame's main world only)

  var worldProbeExtensionURL: URL { EngineHarness.fixturesRoot(harness.options).appendingPathComponent("world-probe") }

  /// `window.dew` and Dew user scripts must exist in the page's main world and nowhere else: not in the
  /// isolated worlds of extension content scripts (the E2E probe and the world probe, which reports what its world
  /// sees), not in a DevTools-created isolated world. Uses extensions already loaded with --load-extension, else
  /// loads them unpacked.
  func suiteWorlds() async {
    let ext = engine.extensions
    var ids: [String: String] = [:]
    for (name, url) in [("Dew E2E Probe", probeExtensionURL), ("Dew World Probe", worldProbeExtensionURL)] {
      if let e = ext.installed.first(where: { $0.name == name && $0.isEnabled }) {
        ids[name] = e.id
      } else {
        do { ids[name] = try await ext.loadUnpacked(at: url) } catch { notes.append("loadUnpacked \(name): \(error)") }
      }
    }
    check("extensions-loaded", ids.count == 2, "\(ids)")
    // Each script appends its kind to a world-local global and, once the DOM exists, "<world>;" to a shared DOM
    // attribute (world = "ext:<id>" where extension bindings exist, else "main").
    func marker(_ kind: String) -> String {
      """
      (function () {
        window.__dewWorldUS = (window.__dewWorldUS || '') + '\(kind);';
        var mark = function () {
          var w = (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.id) ? 'ext:' + chrome.runtime.id : 'main';
          var r = document.documentElement;
          r.setAttribute('data-sgworld-\(kind)', (r.getAttribute('data-sgworld-\(kind)') || '') + w + ';');
        };
        if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', mark, {once: true}); else setTimeout(mark, 0);
      })();
      """
    }
    engine.setUserScripts([UserScript(name: "world-start", source: marker("start"), injectionTime: .documentStart),
                           UserScript(name: "world-end", source: marker("end"), injectionTime: .documentEnd)])
    defer { engine.setUserScripts([]) }
    let tab = harness.newTab(url: fixture("basic.html?worlds"))
    _ = await waitLoaded(tab.handle)
    let h = tab.handle
    // Both extensions' content scripts ran (their isolated worlds exist).
    let probeRan = await evalWait(h, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 6)
    let csRaw = await evalWait(h, "document.documentElement.hasAttribute('data-sgworld-cs')", equals: "true", timeout: 6)
    let cs = await eval(h, "document.documentElement.getAttribute('data-sgworld-cs')")
    check("extension-worlds-exist", probeRan == "\"cs-ran\"" && csRaw == "true", "e2eProbe=\(probeRan ?? "nil") worldProbe=\(cs ?? "nil")")

    // Main world: bridge + both scripts, once.
    let main = await eval(h, "typeof window.dew + '|' + typeof (window.dew && window.dew.postMessage) + '|' + (window.__dewWorldUS || '')")
    check("main-world-has-bridge-and-scripts", main == "\"object|function|start;end;\"", "main=\(main ?? "nil")")
    let marks = await eval(h, "(document.documentElement.getAttribute('data-sgworld-start') || '') + ' ' + (document.documentElement.getAttribute('data-sgworld-end') || '')")
    check("user-scripts-main-world-only", marks == "\"main; main;\"", "start/end worlds=\(marks ?? "nil") (ext:<id> = ran in that extension's isolated world)")

    // The world probe's isolated world sees neither the bridge nor the scripts.
    var csBridge = "?", csUS = "?"
    if let cs, let outer = try? JSONSerialization.jsonObject(with: Data(cs.utf8), options: .fragmentsAllowed) as? String,
       let o = try? JSONSerialization.jsonObject(with: Data(outer.utf8)) as? [String: Any] {
      csBridge = o["bridge"] as? String ?? "?"
      csUS = o["us"] as? String ?? "?"
    }
    check("extension-world-has-no-bridge", csBridge == "undefined", "typeof window.dew in the world probe's isolated world = \(csBridge)")
    check("extension-world-has-no-user-scripts", csUS == "", "window.__dewWorldUS in the world probe's isolated world = '\(csUS)'")

    // A DevTools isolated world (Page.createIsolatedWorld) is not the main world either.
    var devtoolsWorld = "?"
    let (tree, treeErr) = await DewEngineBootstrap.devTools(h, method: "Page.getFrameTree", params: nil)
    if let tree, let t = try? JSONSerialization.jsonObject(with: Data(tree.utf8)) as? [String: Any],
       let frameID = ((t["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String {
      let (world, _) = await DewEngineBootstrap.devTools(h, method: "Page.createIsolatedWorld", params: "{\"frameId\":\"\(frameID)\",\"worldName\":\"dew-selftest\"}")
      if let world, let w = try? JSONSerialization.jsonObject(with: Data(world.utf8)) as? [String: Any], let ctx = w["executionContextId"] as? Int {
        let expr = "typeof window.dew + '|' + (window.__dewWorldUS || '')"
        let (r, e) = await DewEngineBootstrap.devTools(h, method: "Runtime.evaluate", params: "{\"expression\":\"\(expr)\",\"contextId\":\(ctx),\"returnByValue\":true}")
        if let r, let o = try? JSONSerialization.jsonObject(with: Data(r.utf8)) as? [String: Any] {
          devtoolsWorld = ((o["result"] as? [String: Any])?["value"] as? String) ?? r
        } else {
          devtoolsWorld = "error \(e ?? "?")"
        }
      } else {
        devtoolsWorld = "createIsolatedWorld: \(world ?? "nil")"
      }
    } else {
      devtoolsWorld = "getFrameTree: \(tree ?? "nil") \(treeErr ?? "")"
    }
    check("devtools-world-has-no-bridge", devtoolsWorld == "undefined|", "devtools isolated world: \(devtoolsWorld)")

    // The bridge still reaches the app from the main world.
    let before = harness.scriptMessages.count
    _ = await eval(h, "window.dew.postMessage('dew.worlds', 'main'); true")
    let got = await waitUntil(3) { self.harness.scriptMessages.dropFirst(before).contains { $0.name == "dew.worlds" } }
    let msgs = harness.scriptMessages.dropFirst(before).filter { $0.name == "dew.worlds" }
    check("main-world-bridge-posts-once", got && msgs.count == 1 && msgs.first?.body == "main", "messages=\(msgs.map { "\($0.name):\($0.body) main=\($0.main)" })")
    tab.handle.close(force: true)
  }
  // MARK: nodew (developer mode's "Run this page without Dew")

  /// "Run this page without Dew" (`BrowserHandle.setRunsWithoutDew`): the page reloads with nothing of Dew's in its main
  /// frame or a cross-site frame (no `window.dew`, the passkey stand-ins' getters native), its content still counts as
  /// loaded, it holds across a same-site navigation, and a navigation to another site has Dew's scripts again.
  func suiteNoDew() async {
    // The checks read the page as developer mode's own tools do (a page without Dew refuses the app's script calls).
    await DeveloperMode.$bypassesNoDewGate.withValue(true) { await noDewChecks() }
  }

  private func noDewChecks() async {
    engine.setUserScripts([BrokenLinkRepair.userScript])
    defer { engine.setUserScripts([]) }
    let tab = harness.newTab(url: fixture("crossorigin-frame.html"))
    let h = tab.handle
    _ = await waitLoaded(h)
    let otherHost = altFixtures.host ?? "localhost"
    let env = ProcessInfo.processInfo.environment
    let diag = DewEngineBootstrap.diagnostics(engine)
    let zeroJSSubframes = (diag["nativeSubframeBootstrap"] as? Bool) == true
      && (diag["nativePasskeyGate"] as? Bool) == true
      && (diag["passkeyDialog"] as? Bool) == true
      && env["DEW_ENGINE_NO_NATIVE_BOOTSTRAP"] == nil
      && env["DEW_ENGINE_NO_NATIVE_BROKEN_LINK"] == nil
      && env["DEW_ENGINE_NO_NATIVE_EDIT"] == nil
      && env["DEW_ENGINE_NO_NATIVE_PRINT_HOLD"] == nil
      && env["DEW_ENGINE_NO_NATIVE_MEDIA_WAKE"] == nil
      && env["DEW_ENGINE_NO_EDIT_OBSERVER"] == nil
      && env["DEW_ENGINE_NO_MEDIA_OBSERVER"] == nil
      && env["DEW_ENGINE_NO_NATIVE_FORM_SIGNAL"] == nil
      && env["DEW_MEDIA_EAGER"] == nil
      && env["DEW_PASSKEY_JS_GATE"] == nil
    let brokenLinkJS = "(() => { const a = document.createElement('a'); a.setAttribute('href', 'https://example.com%5C/p'); let seen = null; a.addEventListener('click', e => { e.preventDefault(); seen = a.getAttribute('href'); }); document.body.appendChild(a); a.click(); a.remove(); return seen; })()"
    // What the cross-site frame's main world has, posted up to the page (its own world, read from the main frame).
    func frameProbe() async -> String? {
      _ = await eval(h, "window.__frameDew = null; window.addEventListener('message', e => { window.__frameDew = e.data; }); true")
      for _ in 0..<20 {
        _ = h.runScript("parent.postMessage('frame:' + typeof window.dew + '|' + (\(brokenLinkJS)), '*')") { $0.host() == otherHost }
        try? await Task.sleep(nanoseconds: 250_000_000)
        if let answer = await eval(h, "window.__frameDew"), answer != "null" { return answer }
      }
      return nil
    }
    let credentialsNative = "(() => { const d = Object.getOwnPropertyDescriptor(Navigator.prototype, 'credentials'); "
      + "return !!(d && d.get && /\\[native code\\]/.test(Function.prototype.toString.call(d.get))); })()"
    // The page report's console read: nothing recorded beforehand, the renderer's own kept messages read on demand
    // (`DeveloperConsole`), an uncaught error with its line included.
    _ = await eval(h, "console.error('nodew-console-error'); console.log('nodew-console-log'); setTimeout(() => { throw new Error('nodew-uncaught') }, 0); true")
    try? await Task.sleep(nanoseconds: 300_000_000)
    let console = await DeveloperConsole.read(h) ?? []
    let texts = console.map(\.message)
    check("console-read-on-demand", texts.contains("nodew-console-error") && texts.contains { $0.contains("nodew-uncaught") }
          && !texts.contains("nodew-console-log"), "messages: \(texts.suffix(8))")
    // evaluateJavaScript returns JSON, which writes `/` as `\/`: compare the decoded strings.
    func decoded(_ json: String?) -> String? {
      json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) as? String } ?? json
    }
    let mainBefore = decoded(await eval(h, "typeof window.dew"))
    let mainLinkBefore = decoded(await eval(h, brokenLinkJS))
    let frameBefore = decoded(await frameProbe())
    let expectedFrameBefore = zeroJSSubframes ? "frame:undefined|https://example.com/p" : "frame:object|https://example.com/p"
    check("dew-scripts-there-before",
          mainBefore == "object" && mainLinkBefore == "https://example.com/p" && frameBefore == expectedFrameBefore,
          "main=\(mainBefore ?? "nil") link=\(mainLinkBefore ?? "nil") frame=\(frameBefore ?? "nil")")

    h.setRunsWithoutDew(true)
    _ = await waitUntil(8) { h.state.runsWithoutDew && h.state.isLoading }
    _ = await waitUntil(15) { !h.state.isLoading && h.state.mainContentLoadedAt != nil }
    check("no-dew-on-for-site", h.state.runsWithoutDew && h.state.runsWithoutDewSite == fixtures.host, "site=\(h.state.runsWithoutDewSite ?? "nil")")
    check("no-dew-content-loaded", h.state.mainContentLoadedAt != nil, "the load's end stands in for DOMContentLoaded's report")
    let mainOff = decoded(await eval(h, "typeof window.dew"))
    let mainLinkOff = decoded(await eval(h, brokenLinkJS))
    let gateOff = await eval(h, credentialsNative)
    let frameOff = decoded(await frameProbe())
    check("no-dew-main-frame", mainOff == "undefined" && mainLinkOff == "https://example.com%5C/p",
          "typeof window.dew = \(mainOff ?? "nil") link = \(mainLinkOff ?? "nil")")
    check("no-dew-passkey-stand-ins", gateOff == "true", "navigator.credentials getter native = \(gateOff ?? "nil")")
    check("no-dew-cross-site-frame", frameOff == "frame:undefined|https://example.com%5C/p", "frame=\(frameOff ?? "nil")")
    // The app's own script calls are refused for the visit (page tweaks, Hindsight, agents' reads…).
    let refused = await DeveloperMode.$bypassesNoDewGate.withValue(false) { () -> String in
      do { _ = try await h.evaluateJavaScript("1"); return "ran" } catch { return String(describing: error) }
    }
    let refusedWorld = await DeveloperMode.$bypassesNoDewGate.withValue(false) { () -> String in
      do { _ = try await h.devToolsMethod("Page.createIsolatedWorld", params: ["frameId": "x"]); return "ran" } catch { return String(describing: error) }
    }
    check("no-dew-refuses-app-scripts", refused.contains("without Dew") && refusedWorld.contains("without Dew"), "evaluate: \(refused); world: \(refusedWorld)")
    // The page report's console read goes through on a page without Dew (it only reads).
    _ = await eval(h, "console.warn('nodew-console-without-dew'); true")
    let consoleWithout = await DeveloperMode.$bypassesNoDewGate.withValue(false) { await DeveloperConsole.read(h) }
    check("console-read-without-dew", consoleWithout?.contains { $0.message == "nodew-console-without-dew" && !$0.isError } == true,
          "messages: \(consoleWithout?.map(\.message).suffix(6) ?? [])")

    // A link to another app (mailto:) or a load that commits nothing doesn't end the visit: only another site's document.
    _ = h.runScript("location.href = 'mailto:dew-selftest@example.com'") { $0.host() == self.fixtures.host }
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    let afterMailto = await eval(h, "typeof window.dew")
    check("no-dew-holds-after-mailto", h.state.runsWithoutDew && afterMailto == "\"undefined\"", "runs=\(h.state.runsWithoutDew) dew=\(afterMailto ?? "nil")")

    // The same site: still without Dew.
    h.load(fixture("basic.html?nodew-same-site"))
    _ = await waitUntil(15) { h.state.documentURL?.query() == "nodew-same-site" && !h.state.isLoading }
    let sameSite = await eval(h, "typeof window.dew")
    check("no-dew-holds-on-the-site", h.state.runsWithoutDew && sameSite == "\"undefined\"", "runs=\(h.state.runsWithoutDew) dew=\(sameSite ?? "nil")")

    // Another site: Dew's scripts again, and the switch reads off.
    h.load(altFixture("basic.html?nodew-other-site"))
    _ = await waitUntil(15) { h.state.documentURL?.query() == "nodew-other-site" && !h.state.isLoading }
    let otherSite = await eval(h, "typeof window.dew")
    check("dew-back-on-another-site", !h.state.runsWithoutDew && otherSite == "\"object\"", "runs=\(h.state.runsWithoutDew) dew=\(otherSite ?? "nil")")
    h.close(force: true)
  }

  // MARK: slowmotion: developer mode's Slow motion on a page (`DeveloperSlowMotion`)

  /// A CSS animation's progress over one second of wall time: about a second at Normal, about a quarter at 4× slower
  /// (the page's own session, `Animation.setPlaybackRate`), a second again once back at Normal (the session closed),
  /// and still slowed after a reload while slowed (the rate holds in the page's next document).
  func suiteSlowMotion() async {
    let tab = harness.newTab(url: fixture("basic.html?slowmotion"))
    let h = tab.handle
    _ = await waitLoaded(h)
    let setUp = "(() => { const s = document.createElement('style'); s.textContent = '@keyframes dewslow { from { transform: translateX(0) } to { transform: translateX(100px) } } #dewslow { width: 10px; height: 10px; background: red; animation: dewslow 100s linear infinite }'; document.head.appendChild(s); const d = document.createElement('div'); d.id = 'dewslow'; document.body.appendChild(d); return true; })()"
    let time = "(() => { const a = document.getAnimations()[0]; return a ? String(a.currentTime) : 'none'; })()"
    /// The animation's progress, in its milliseconds, over a second.
    func progress() async -> Double? {
      guard let a = (await eval(h, time)).flatMap({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }) else { return nil }
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      guard let b = (await eval(h, time)).flatMap({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }) else { return nil }
      return b - a
    }
    _ = await eval(h, setUp)
    let normal = await progress() ?? 0
    check("slowmotion-normal", normal > 700 && normal < 1400, "progress over 1 s: \(Int(normal)) ms")

    let slow = DeveloperSlowMotion()
    slow.setRate(DeveloperSpeed.fourTimesSlower.rate)
    slow.slow(h)
    _ = await waitUntil(5) { slow.count == 1 }
    try? await Task.sleep(nanoseconds: 500_000_000)  // the session opens and the rate is set
    let slowed = await progress() ?? 0
    check("slowmotion-4x-slower", slowed > 150 && slowed < 400, "progress over 1 s: \(Int(slowed)) ms (Normal: \(Int(normal)))")

    h.reload(ignoringCache: false)
    _ = await waitLoaded(h)
    _ = await eval(h, setUp)
    let reloaded = await progress() ?? 0
    check("slowmotion-holds-after-reload", reloaded > 150 && reloaded < 400, "progress over 1 s: \(Int(reloaded)) ms")

    slow.setRate(1)
    try? await Task.sleep(nanoseconds: 500_000_000)
    let back = await progress() ?? 0
    check("slowmotion-back-to-normal", back > 700 && back < 1400 && slow.count == 0, "progress over 1 s: \(Int(back)) ms, pages slowed: \(slow.count)")
    h.close(force: true)
  }

  // MARK: evalbusy (network): why evaluateJavaScript right after load can take seconds on heavy sites

  /// For each URL (SELFTEST_EVAL_URLS, comma-separated): load it visible, then time evaluations right after the load
  /// finishes — a plain expression (CDP round trip; V8 can interrupt running JS for it), a 0 ms and a 400 ms timer
  /// promise (need the page's event loop), the realworld suite's metrics script, and the page's long tasks so far.
  /// Three rounds, 2 s apart.
  func suiteEvalBusy() async {
    let env = ProcessInfo.processInfo.environment
    let urls = (env["SELFTEST_EVAL_URLS"] ?? "https://www.youtube.com/watch?v=aqz-KE-bpKQ,https://www.figma.com/community")
      .split(separator: ",").compactMap { URL(string: String($0)) }
    let longTasks = "new Promise(r => { let tot = 0, n = 0; try { new PerformanceObserver(l => { for (const e of l.getEntries()) { tot += e.duration; n++; } }).observe({type: 'longtask', buffered: true}); } catch (e) {} setTimeout(() => r(n + ' long tasks ' + Math.round(tot) + ' ms'), 0); })"
    let metrics = "(async () => { const lcp = await new Promise(r => { let last = null; try { new PerformanceObserver(l => { const e = l.getEntries(); if (e.length) last = e[e.length - 1].startTime; }).observe({type: 'largest-contentful-paint', buffered: true}); } catch (e) {} setTimeout(() => r(last), 400); }); return {lcp, nodes: document.getElementsByTagName('*').length}; })()"
    for url in urls {
      let t0 = Date()
      let tab = harness.newTab(url: url)
      let loaded = await waitLoaded(tab.handle, timeout: 45)
      let loadMs = Date().timeIntervalSince(t0) * 1000
      var rows: [String] = []
      for round in 0..<3 {
        if round > 0 { await sleepSeconds(2) }
        var parts: [String] = []
        for (label, js) in [("expr", "1"), ("timer0", "new Promise(r => { const t = performance.now(); setTimeout(() => r(Math.round(performance.now() - t)), 0); })"),
                            ("timer400", "new Promise(r => setTimeout(() => r(1), 400))"), ("metrics", metrics), ("longtasks", longTasks),
                            ("state", "document.visibilityState + ' ' + document.readyState + ' ' + location.host")] {
          let s = Date()
          let r = await eval(tab.handle, js)
          parts.append("\(label) \(Int(Date().timeIntervalSince(s) * 1000)) ms → \(String((r ?? "nil").prefix(60)))")
        }
        rows.append("round \(round): " + parts.joined(separator: "; "))
      }
      progress("evalbusy \(url.host ?? "?"): " + rows.joined(separator: " | "))
      check("evalbusy-\(url.host ?? "?")", loaded, "loaded=\(loaded) in \(Int(loadMs)) ms | " + rows.joined(separator: " | "))
      tab.handle.close(force: true)
      await sleepSeconds(1)
    }
  }

  // MARK: Chrome Web Store install (network)

  /// uBlock Origin Lite through the real Chrome Web Store: "Add to Dew" (the store's "Add to Chrome", renamed by the
  /// engine) → Chrome's install flow, which asks Dew (patch 0032: onInstallRequest, declined, then approved; Chrome makes
  /// no dialog) → listed in `installed`. On an engine without the patch Chrome's own dialog asks a person: the install
  /// checks are ENV there.
  func suiteWebStore() async {
    let ext = engine.extensions
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0) }
    defer { ext.onInstallRequest = nil }
    let tab = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(uBOL)")!)
    let loaded = await waitStoreLoaded(tab.handle)
    let hook = await evalWait(tab.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                              equals: "true", timeout: 10)
    check("webstore-hook-installed", loaded && hook == "true", "loaded=\(loaded) hook=\(hook ?? "nil") url=\(tab.handle.state.url?.absoluteString ?? "nil")")
    let clickJS = """
      (() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''));
               if (!b) return 'no-button:' + [...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).filter(Boolean).slice(0, 12).join('|');
               b.click(); return 'clicked'; })()
      """
    let hasButton = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    // The label on its own (the click above takes either): a change in the store's markup shows here, not as a broken install.
    let label = await eval(tab.handle, "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).find(t => /^Add to /.test(t)) || ''")
    check("webstore-label-says-dew", label == "\"Add to Dew\"", "label=\(label ?? "nil")")
    // The live "Switch to Chrome?" callout (the Google bar's frame, when the store shows one: not every visit) never shows,
    // once the frame itself has said it names Chrome (`data-dew-callout`, set only by its answer): hidden before any
    // answer, so the check waits for it.
    let callout = """
      (() => { const f = document.querySelector('div > iframe[name=callout]'); if (!f) return 'no callout';
        return (f.parentElement.getAttribute('data-dew-callout') || 'no answer') + '|' + getComputedStyle(f.parentElement).display; })()
      """
    let shownCallout = await evalWait(tab.handle, callout, equals: "\"chrome|none\"", timeout: 12)
    check("webstore-card-hidden-live", shownCallout == "\"chrome|none\"" || shownCallout == "\"no callout\"", "callout=\(shownCallout ?? "nil")")
    // The store's button can be there before its handler is: click again until it asks (at most 3 times). A slow
    // handler can then ask twice: the first request is the one answered, the others are declined.
    // With patch 0032 Chrome asks Dew and makes no dialog at all, declined or approved.
    guard DewEngineBootstrap.asksExtensionPrompts else {
      envBlocked("webstore-install", "engine without patch 0032: Chrome's own dialog asks, and a person answers it")
      return
    }
    let madeBefore = DewEngineBootstrap.viewsDialogWindowsMade
    var click1: String?
    var got1 = false
    for _ in 0..<3 where !got1 {
      click1 = await eval(tab.handle, clickJS, gesture: true)
      got1 = await waitUntil(6) { !requests.isEmpty }
    }
    let r1 = requests.first
    check("webstore-install-request", got1 && r1?.extensionID == uBOL && !(r1?.permissions.isEmpty ?? true) && (r1?.iconPNG?.count ?? 0) > 100,
          "button=\(hasButton ?? "nil") click=\(click1 ?? "nil") id=\(r1?.extensionID ?? "nil") name=\(r1?.name ?? "nil") perms=\(r1?.permissions ?? []) icon=\(r1?.iconPNG?.count ?? 0)")
    guard let r1 else { _ = capture("webstore-no-request"); return }
    // Decline: nothing installs, the page's button comes back.
    r1.respond(install: false)
    await sleepSeconds(2)
    for extra in requests.dropFirst() { extra.respond(install: false) }
    let notInstalled = !ext.installed.contains { $0.id == uBOL }
    let hasButtonAgain = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 10)
    check("webstore-decline", notInstalled && hasButtonAgain == "true", "installed=\(!notInstalled) button=\(hasButtonAgain ?? "nil")")
    // Approve: Chrome downloads and installs.
    let t0 = Date()
    let base2 = requests.count
    let click2 = await eval(tab.handle, clickJS, gesture: true)
    let got2 = await waitUntil(15) { requests.count > base2 }
    let activation = await ActivationWatch.start()
    // No Chrome window on screen meanwhile: sampled every millisecond (the window server's alpha too), so one seen for a
    // moment fails.
    let dialogSampler = ForeignWindowSampler(exclude: [harness.window], seenOnly: true)
    dialogSampler.start()
    if got2 { requests[base2].respond(install: true) }
    let installed = await waitUntil(60) { ext.installed.contains { $0.id == uBOL } }
    for extra in requests.dropFirst(base2 + 1) { extra.respond(install: false) }
    await sleepSeconds(1)
    dialogSampler.stop()
    activation.stop()
    check("webstore-install-dialog-never-shown", got2 && dialogSampler.problems.isEmpty,
          "seen=\(dialogSampler.problems.prefix(6)) samples=\(dialogSampler.samples)")
    // Approving in Dew's prompt must not bring a Dew in the background forward.
    checkActivation("webstore-install", activation)
    metrics["webstore.installMs"] = Date().timeIntervalSince(t0) * 1000
    let info = ext.installed.first { $0.id == uBOL }
    let strayDialogs = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidgetMacNSWindow") }
    let madeInStore = DewEngineBootstrap.viewsDialogWindowsMade - madeBefore
    let watcher = DewEngineBootstrap.viewsDialogWatcherInstalled  // without it, 0 means nothing
    metrics["webstore.chromeDialogWindowsMade"] = Double(madeInStore)
    check("webstore-no-chrome-dialog-made", watcher && madeInStore == 0, "Chrome Views dialog windows made while declining and installing: \(madeInStore) (counted: \(watcher))")
    check("webstore-install", got2 && installed && info?.isEnabled == true && (info?.iconPNG?.count ?? 0) > 100,
          "click=\(click2 ?? "nil") installed=\(installed) info=\(info.map { "\($0.name)@\($0.version) en=\($0.isEnabled) icon=\($0.iconPNG?.count ?? 0)" } ?? "nil") stray=\(strayDialogs.map { $0.className }) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
    await sleepSeconds(1.5)
    let alive = await eval(tab.handle, "document.readyState")
    check("webstore-no-crash", alive != nil && !tab.handle.state.isCrashed, "readyState=\(alive ?? "nil") key=\(NSApp.keyWindow?.className ?? "nil")")
    _ = capture("webstore-installed")
    var gone = !installed
    if installed {
      try? await ext.uninstall(uBOL)
      gone = await waitUntil(6) { !ext.installed.contains { $0.id == uBOL } }
      check("webstore-uninstall", gone, "")
    }
    guard gone else { return }
    await installFromStorePageBehind(uBOL, profile: .shared, prefix: "webstore")
    if ext.installed.contains(where: { $0.id == uBOL }) { try? await ext.uninstall(uBOL) }
    await installWithNoPageOpen()
    await welcomePageAfterInstall()
  }

  /// The store page closed, and with it every page of its profile, while its extension downloads. Without patch 0032 v2
  /// Chrome then makes a window with no tab for the download's install prompt and crashes on it (Dew quits), and after
  /// the install a window with a New Tab page for its "added" bubble. With v2 Chrome makes neither. Google Translate's
  /// onInstalled opens no page of its own, so every browser Chrome makes meanwhile is Chrome's. A crash ends the run,
  /// which fails it. On an engine without v2 it runs only with SELFTEST_NO_PAGE_INSTALL=1 (the crash's reproduction):
  /// otherwise every webstore run there would end at it.
  func installWithNoPageOpen() async {
    let forced = ProcessInfo.processInfo.environment["SELFTEST_NO_PAGE_INSTALL"] == "1"
    guard DewEngineBootstrap.asksExtensionPrompts && (DewEngineBootstrap.showsNothingAfterInstalls || forced) else {
      envBlocked("webstore-no-page-install", "engine without patch 0032 v2: a store download whose profile has no page open when it ends crashes Dew there "
                 + "(SELFTEST_NO_PAGE_INSTALL=1 runs it anyway)")
      return
    }
    let translate = "aapbdbdomjkkjkaonfhkkikfgjllcleb"
    let ext = engine.extensions
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0) }
    defer { ext.onInstallRequest = nil }
    // A workspace with separate cookies: its store page is the profile's only page. Its extension sync runs first.
    let profileID = "dew-no-page-install-\(UUID().uuidString.prefix(8))"
    let syncs = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
    let tab = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(translate)")!, profile: .isolated(id: profileID))
    let loaded = await waitStoreLoaded(tab.handle)
    _ = await waitIsolatedSync(after: syncs, profileID: profileID, timeout: 30)
    _ = await evalWait(tab.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                       equals: "true", timeout: 15)
    // The store calls completeInstall once the person said yes: the page closes right then, while Chrome downloads.
    _ = await eval(tab.handle, """
      (() => { const w = chrome.webstorePrivate, c = w.completeInstall; \
      w.completeInstall = function (...a) { window.__dewCompleteInstall = true; return c.apply(this, a); }; return 'ok'; })()
      """)
    _ = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    var asked = false
    for _ in 0..<3 where !asked {
      _ = await eval(tab.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (b) b.click(); })()", gesture: true)
      asked = await waitUntil(6) { !requests.isEmpty }
    }
    let adoptedBefore = DewEngineBootstrap.unparentedBrowsersAdopted
    let deliveredBefore = harness.unparented.count
    requests.first?.respond(install: true)
    for extra in requests.dropFirst() { extra.respond(install: false) }
    var completeCalled = false
    let t0 = Date()
    while asked && Date().timeIntervalSince(t0) < 15 && !completeCalled {
      completeCalled = await eval(tab.handle, "window.__dewCompleteInstall === true") == "true"
      if !completeCalled { await sleepSeconds(0.05) }
    }
    tab.handle.close(force: true)
    // Nothing may open a page in the profile until the install is done: asking for its extensions opens Dew's hidden
    // management page there, and Chrome then finds that window and makes no New Tab page.
    let t1 = Date()
    _ = await waitUntil(completeCalled ? 12 : 0) { DewEngineBootstrap.unparentedBrowsersAdopted > adoptedBefore }
    await sleepSeconds(1)
    let made = DewEngineBootstrap.unparentedBrowsersAdopted - adoptedBefore
    let delivered = harness.unparented.count - deliveredBefore
    let installed = (await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []).contains { $0.id == translate }
    metrics["webstore.noPageInstallChromeMadeBrowsers"] = Double(made)
    let detail = "loaded=\(loaded) asked=\(asked) completeInstall=\(completeCalled) installed=\(installed) " +
      "made by Chrome=\(made) delivered=\(delivered) ms=\(Int(Date().timeIntervalSince(t1) * 1000))"
    check("webstore-no-page-install", loaded && asked && completeCalled && installed, detail)
    check("webstore-no-page-install-no-new-tab", installed && made == 0 && delivered == 0, detail)
    for h in harness.unparented.dropFirst(deliveredBefore) { h.close(force: true) }
    if ext.installed.contains(where: { $0.id == translate }) { try? await ext.uninstall(translate) }
    await engine.deleteProfileData(.isolated(id: profileID))
  }

  /// An extension's own welcome page, opened by its onInstalled right after a store install (Proton Pass: "Thank you for
  /// installing"), reaches the app: only Chrome's own post-install New Tab page was ever to be dropped.
  func welcomePageAfterInstall() async {
    guard DewEngineBootstrap.asksExtensionPrompts else {
      envBlocked("webstore-welcome-page-shows", "engine without patch 0032: Chrome's own dialog asks, and a person answers it")
      return
    }
    let protonPass = "ghmbeldphafepmbegfdlkpapadhbakde"
    let ext = engine.extensions
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0) }
    defer { ext.onInstallRequest = nil }
    let tab = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(protonPass)")!)
    defer { tab.handle.close(force: true) }
    let loaded = await waitStoreLoaded(tab.handle)
    _ = await evalWait(tab.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                       equals: "true", timeout: 15)
    _ = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    var asked = false
    for _ in 0..<3 where !asked {
      _ = await eval(tab.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (b) b.click(); })()", gesture: true)
      asked = await waitUntil(6) { !requests.isEmpty }
    }
    let deliveredBefore = harness.unparented.count
    requests.first?.respond(install: true)
    for extra in requests.dropFirst() { extra.respond(install: false) }
    let installed = await waitUntil(60) { ext.installed.contains { $0.id == protonPass } }
    func addresses() -> [String] {
      harness.unparented.dropFirst(deliveredBefore).map { $0.state.url?.absoluteString ?? "" }
    }
    let welcomed = await waitUntil(20) { addresses().contains { URL(string: $0)?.host?.hasSuffix("proton.me") == true } }
    await sleepSeconds(1)
    let shown = addresses()
    let newTabs = shown.filter { $0.isEmpty || $0.hasPrefix("chrome://newtab") || $0.hasPrefix("chrome://new-tab-page") }
    check("webstore-welcome-page-shows", loaded && asked && installed && welcomed && newTabs.isEmpty,
          "loaded=\(loaded) asked=\(asked) installed=\(installed) delivered=\(shown.map { URL(string: $0).map { ($0.host ?? "") + $0.path } ?? $0 })")
    _ = capture("webstore-welcome-page")
    for h in harness.unparented.dropFirst(deliveredBefore) { h.close(force: true) }
    if ext.installed.contains(where: { $0.id == protonPass }) { try? await ext.uninstall(protonPass) }
  }

  /// "Add to Dew" on a store page behind another (`dew open --background`, then `dew click --tab`): the page has no
  /// window. Checks Chrome asks Dew (patch 0032) and the install completes with no Chrome dialog made or shown and the
  /// app not activated. ENV on an engine without the patch, where Chrome's own dialog asks a person.
  func installFromStorePageBehind(_ id: String, profile: ProfileKind, prefix: String) async {
    guard DewEngineBootstrap.asksExtensionPrompts else {
      envBlocked("\(prefix)-install-from-page-behind", "engine without patch 0032: Chrome's own dialog asks, and a person answers it")
      return
    }
    let ext = engine.extensions
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0) }
    defer { ext.onInstallRequest = nil }
    let tab = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(id)")!, profile: profile, select: false)
    defer { tab.handle.close(force: true) }
    let loaded = await waitStoreLoaded(tab.handle)
    _ = await evalWait(tab.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                       equals: "true", timeout: 15)
    _ = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    // As `dew click --tab` does for a page behind another (DewCommands.wake): a hidden page's store doesn't act on a
    // click; focus emulation makes it visible to itself without giving it a window.
    _ = try? await tab.handle.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": true])
    _ = await evalWait(tab.handle, "document.hidden", equals: "false", timeout: 3)
    var click: String?
    var asked = false
    for _ in 0..<3 where !asked {
      click = await eval(tab.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", gesture: true)
      asked = await waitUntil(6) { !requests.isEmpty }
    }
    let inWindow = tab.handle.view.window != nil
    let activation = await ActivationWatch.start()
    var shown: [String] = []
    let dialogSampler = ForeignWindowSampler(exclude: [harness.window], seenOnly: true)  // the window server's alpha too
    dialogSampler.start()
    let madeBefore = DewEngineBootstrap.viewsDialogWindowsMade
    let t0 = Date()
    requests.first?.respond(install: true)
    for extra in requests.dropFirst() { extra.respond(install: false) }  // a slow handler asked twice
    let installed = await waitUntil(60) {
      for w in NSApp.windows where w.isVisible && w.alphaValue > 0.05 && w.className.contains("NativeWidgetMacNSWindow") {
        let d = "\(w.className) \(Int(w.frame.width))x\(Int(w.frame.height)) alpha=\(w.alphaValue)"
        if !shown.contains(d) { shown.append(d) }
      }
      return ext.installed.contains { $0.id == id }
    }
    metrics["\(prefix).behindInstallMs"] = Date().timeIntervalSince(t0) * 1000
    await sleepSeconds(1.5)
    dialogSampler.stop()
    shown += dialogSampler.problems.prefix(6)
    activation.stop()
    let button = await eval(tab.handle, "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).filter(t => /Dew|Chrome/.test(t)).join('|')")
    check("\(prefix)-install-from-page-behind", loaded && asked && !inWindow && installed,
          "loaded=\(loaded) click=\(click ?? "nil") asked=\(asked) inWindow=\(inWindow) installed=\(installed) button=\(button ?? "nil") ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
    check("\(prefix)-page-behind-dialog-never-shown", shown.isEmpty, "shown=\(shown) samples=\(dialogSampler.samples)")
    let madeBehind = DewEngineBootstrap.viewsDialogWindowsMade - madeBefore
    let watcher = DewEngineBootstrap.viewsDialogWatcherInstalled  // without it, 0 means nothing
    metrics["\(prefix).behindChromeDialogWindowsMade"] = Double(madeBehind)
    check("\(prefix)-page-behind-no-chrome-dialog-made", watcher && madeBehind == 0, "Chrome Views dialog windows made: \(madeBehind) (counted: \(watcher))")
    checkActivation("\(prefix)-page-behind", activation)
  }

  /// Dew in the background (the default): approving didn't bring it forward. With SELFTEST_WEBSTORE_FRONT=1, Dew in
  /// front: it stayed there.
  func checkActivation(_ prefix: String, _ watch: ActivationWatch) {
    if watch.inFront {
      check("\(prefix)-with-dew-in-front", watch.wasActive && watch.activeAtEnd, "active before=\(watch.wasActive) after=\(watch.activeAtEnd)")
    } else if watch.wasActive {
      envBlocked("\(prefix)-keeps-app-in-background", "the app stayed active: nothing else could take the front")
    } else {
      check("\(prefix)-keeps-app-in-background", watch.activations == 0 && !watch.activeAtEnd,
            "activations=\(watch.activations) active=\(watch.activeAtEnd)")
    }
  }

  // MARK: drm (network)

  /// Widevine: Chromium's component updater installs the CDM into the profile (needs Chromium patch 0005 on CEF 154,
  /// whose stock build never installs a component; CEF 156 has the fix itself), then a Widevine-encrypted stream plays. Needs the network: Google's component servers,
  /// Shaka Player's demo stream and license proxy. Run with `--component-updater=disable-background-downloads,fast-update`:
  /// Chromium's macOS background downloader uses one NSURLSession identifier per bundle id, so its downloads can stall
  /// while another Dew copy is running.
  func suiteDRM() async {
    func object(_ raw: String?) -> [String: Any]? {
      guard let raw, let outer = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String else { return nil }
      return try? JSONSerialization.jsonObject(with: Data(outer.utf8)) as? [String: Any]
    }
    let tab = harness.newTab(url: fixture("drm.html"))
    _ = await waitLoaded(tab.handle)
    let t0 = Date()
    var access: [String: Any]?
    // The first component update check runs shortly after launch; the CDM is about 20 MB.
    while Date().timeIntervalSince(t0) < 240 {
      access = object(await eval(tab.handle, "widevine()"))
      if access?["ok"] as? Bool == true { break }
      await sleepSeconds(2)
    }
    let ready = access?["ok"] as? Bool == true
    metrics["drm.cdmReadyMs"] = Date().timeIntervalSince(t0) * 1000
    check("widevine-key-system", ready, "access=\(access ?? [:]) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
    guard ready else { return }
    _ = await eval(tab.handle, "startWidevine()")
    var play: [String: Any]?
    let t1 = Date()
    while Date().timeIntervalSince(t1) < 90 {
      play = object(await eval(tab.handle, "drmResult()"))
      if play?["done"] as? Bool == true { break }
      await sleepSeconds(1)
    }
    let done = play?["done"] as? Bool == true
    let time = play?["t"] as? Double ?? 0
    let frames = play?["frames"] as? Int ?? 0
    check("widevine-playback",
          done && play?["keySystem"] as? String == "com.widevine.alpha" && (play?["licenses"] as? Int ?? 0) >= 1 && time >= 2 && frames > 0,
          "\(done ? "" : "timed out after 90 s; ")play=\(play ?? [:])")
  }

  // MARK: quit (no crash at quit)

  /// Opens a busy session — tabs, a script popup, a mini-window, DevTools, Document PiP, an extension-created tab —
  /// and leaves it all open; the runner then quits through NSApp.terminate and run-selftest.sh asserts that no crash
  /// report was written for this process.
  func suiteQuit() async {
    var tabs: [HarnessTab] = []
    for name in ["basic.html", "basic2.html", "colors.html", "find.html", "focus.html", "media.html"] {
      tabs.append(harness.newTab(url: fixture(name)))
    }
    // Heavy session: 30+ tabs in total, most of them background tabs.
    for i in 0..<26 {
      tabs.append(harness.newTab(url: fixture(i % 2 == 0 ? "basic.html?q=\(i)" : "busy.html?q=\(i)"), select: false))
    }
    // Private pages (an off-the-record profile each), one with a popup, left open at quit.
    for i in 0..<2 {
      tabs.append(harness.newTab(url: fixture("popups.html?private=\(i)"), profile: .incognito(id: UUID().uuidString), select: false))
    }
    for t in tabs { _ = await waitLoaded(t.handle, timeout: 15) }
    let privateOpens = harness.childOpens.count
    _ = await eval(tabs[tabs.count - 1].handle, "window.open(location.origin + '/basic2.html?private-popup=1', 'pq', 'width=320,height=240') ? 'ok' : 'blocked'", gesture: true)
    _ = await waitUntil(6) { self.harness.childOpens.count > privateOpens }
    let opener = tabs[0]
    harness.selectTab(opener)
    let childrenBefore = harness.childOpens.count
    _ = await eval(opener.handle, "window.open('\(fixture("basic2.html").absoluteString)', 'q', 'width=420,height=320') ? 'ok' : 'blocked'", gesture: true)
    let popup = await waitUntil(6) { self.harness.childOpens.count > childrenBefore }
    // Mini-window: a second app window hosting one of the pages.
    let mini = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 480, height: 360), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    mini.isReleasedWhenClosed = false
    mini.title = "Mini window"
    let miniTab = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(miniTab.handle)
    miniTab.handle.view.removeFromSuperview()
    miniTab.handle.view.frame = mini.contentView!.bounds
    miniTab.handle.view.autoresizingMask = [.width, .height]
    mini.contentView!.addSubview(miniTab.handle.view)
    mini.orderFront(nil)
    miniTab.handle.setVisible(true)
    harness.selectTab(tabs[1])
    tabs[1].handle.showDevTools()
    let media = tabs[5]
    harness.selectTab(media)
    let doc = await eval(media.handle, "openDocPiP()", gesture: true)
    let docOn = await waitUntil(5) { media.handle.state.isInPictureInPicture }
    // Extension-created tab (adopted Chrome browser) + its hosted popup left open.
    var adopted = false
    if let probeID = try? await engine.extensions.loadUnpacked(at: probeExtensionURL),
       let p = try? await engine.extensions.openAction(probeID, for: media.handle, presentation: .hosted) {
      let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
      pw.isReleasedWhenClosed = false
      p.view.frame = pw.contentView!.bounds
      pw.contentView!.addSubview(p.view)
      pw.orderFront(nil)
      p.setVisible(true)
      _ = await waitLoaded(p)
      let before = harness.unparented.count
      _ = await eval(p, "chrome.tabs.create({url: '\(fixture("basic2.html").absoluteString)'}).then(t => t.id)")
      adopted = await waitUntil(8) { self.harness.unparented.count > before }
    }
    await sleepSeconds(1)
    let d = DewEngineBootstrap.diagnostics(engine)
    check("quit-session-open", popup && docOn, "tabs=\(harness.tabs.count) popup=\(popup) docPiP=\(doc ?? "nil")/\(docOn) adopted=\(adopted) browsers=\(d["browsers"] ?? "?") ghosts=\(d["ghostWindows"] ?? "?") windows=\(NSApp.windows.count)")
    notes.append("quit: leaving \(d["browsers"] ?? "?") browsers open; NSApp.terminate follows (crash-report check in run-selftest.sh)")
  }
  // MARK: cookies (import track: setCookies must keep host-only / SameSite / session semantics)

  func suiteCookies() async {
    let day = Date().addingTimeInterval(86_400)
    func make(_ p: [HTTPCookiePropertyKey: Any]) -> HTTPCookie { HTTPCookie(properties: p)! }
    let host = "dew-cookie.test"
    let fixtureHost = fixture("basic.html").host ?? "127.0.0.1"
    let cookies = [
      make([.domain: host, .path: "/", .name: "__Host-h", .value: "1", .secure: "TRUE", .sameSitePolicy: "none"]),
      make([.domain: "." + host, .path: "/", .name: "__Secure-s", .value: "2", .secure: "TRUE", .sameSitePolicy: "lax", .expires: day]),
      make([.domain: host, .path: "/", .name: "strict", .value: "3", HTTPCookiePropertyKey("HttpOnly"): "TRUE", .sameSitePolicy: "strict", .expires: day]),
      make([.domain: host, .path: "/", .name: "sess", .value: "4"]),
      make([.domain: fixtureHost, .path: "/", .name: "vis", .value: "5", .sameSitePolicy: "lax"]),
      make([.domain: fixtureHost, .path: "/", .name: "hidden", .value: "6", HTTPCookiePropertyKey("HttpOnly"): "TRUE"]),
    ]
    let n = await engine.setCookies(cookies, profile: .shared)
    check("set-cookies-count", n == cookies.count, "set \(n)/\(cookies.count)")
    let t = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(t.handle)
    let (json, err) = await DewEngineBootstrap.devTools(t.handle, method: "Network.getCookies", params: "{\"urls\":[\"https://\(host)/\"]}")
    var byName: [String: [String: Any]] = [:]
    if let json, let d = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let list = d["cookies"] as? [[String: Any]] {
      for c in list { if let name = c["name"] as? String { byName[name] = c } }
    }
    func desc(_ c: [String: Any]?) -> String {
      guard let c else { return "missing" }
      return "domain=\(c["domain"] ?? "?") secure=\(c["secure"] ?? "?") httpOnly=\(c["httpOnly"] ?? "?") sameSite=\(c["sameSite"] ?? "-") session=\(c["session"] ?? "?")"
    }
    let h = byName["__Host-h"], s = byName["__Secure-s"], st = byName["strict"], se = byName["sess"]
    check("cookie-host-prefix-host-only", h?["domain"] as? String == host && h?["secure"] as? Bool == true && h?["sameSite"] as? String == "None" && h?["session"] as? Bool == true,
          "\(desc(h)) err=\(err ?? "")")
    check("cookie-secure-prefix-domain", s?["domain"] as? String == "." + host && s?["secure"] as? Bool == true && s?["sameSite"] as? String == "Lax" && s?["session"] as? Bool == false,
          desc(s))
    check("cookie-strict-httponly", st?["domain"] as? String == host && st?["httpOnly"] as? Bool == true && st?["sameSite"] as? String == "Strict", desc(st))
    check("cookie-session-unspecified", se?["domain"] as? String == host && se?["session"] as? Bool == true && se?["sameSite"] == nil, desc(se))
    let doc = await eval(t.handle, "document.cookie")
    check("cookie-document-visible", (doc ?? "").contains("vis=5") && !(doc ?? "").contains("hidden=6"), "document.cookie=\(doc ?? "nil")")
    // Read back through the engine API: attributes survive the round trip.
    let back = await DewEngineBootstrap.cookies(engine, for: URL(string: "https://\(host)/")!)
    let bh = back.first { $0.name == "__Host-h" }, bs = back.first { $0.name == "strict" }
    check("cookie-readback", bh?.domain == host && bh?.isSecure == true && bh?.sameSitePolicy?.rawValue == "none" && bh?.isSessionOnly == true
            && bs?.isHTTPOnly == true && bs?.sameSitePolicy == .sameSiteStrict && bs?.isSessionOnly == false,
          back.map { "\($0.name)@\($0.domain) s=\($0.isSecure) h=\($0.isHTTPOnly) ss=\($0.sameSitePolicy?.rawValue ?? "-") sess=\($0.isSessionOnly)" }.joined(separator: "; "))
    await thirdPartyCookiesPerSite()
  }

  /// Third-party cookies per site and the login pop-up rule (pending Chromium patch 0054), with third-party
  /// cookies blocked: a localhost frame on a 127.0.0.1 page (two sites) can't see its own cookie, and its
  /// requestStorageAccess() without a click is refused and reported. A click in a pop-up the page opened by a click, while
  /// it shows localhost, grants localhost storage access on 127.0.0.1 for 30 days: the frame's next requestStorageAccess()
  /// resolves without a click and sees the cookie. Removing the grant refuses it again. "Allow on this site" for 127.0.0.1
  /// lets the frame see its cookie with no call at all; reset blocks it again. A pop-up opened without a click grants
  /// nothing. Not run on an engine without the patch.
  func thirdPartyCookiesPerSite() async {
    guard engine.supportsThirdPartyCookiesPerSite else {
      notes.append("third-party cookies per site: engine without patch 0054, not run")
      return
    }
    engine.setThirdPartyCookiesAllowed(false)
    let embeddedHost = altFixtures.host ?? "localhost"
    let embeddedSite = "http://\(embeddedHost)"
    let topLevelSite = "http://\(fixtures.host ?? "127.0.0.1")"
    let page = fixture("basic.html")
    let cookie = HTTPCookie(properties: [.domain: embeddedHost, .path: "/", .name: "tpc", .value: "1", .secure: "TRUE",
                                         .sameSitePolicy: "none", .expires: Date().addingTimeInterval(3600)])!
    let set = await engine.setCookies([cookie], profile: .shared)
    let frame = altFixture("tpc-frame.html").absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    let t = harness.newTab(url: fixture("tpc-top.html?frame=" + frame))
    _ = await waitLoaded(t.handle)
    /// The frame's answer to "read" or "rsa": {cookie, has, rsa}.
    func ask(_ cmd: String) async -> [String: Any] {
      guard let outer = await eval(t.handle, "ask('\(cmd)')"),
            let inner = try? JSONSerialization.jsonObject(with: Data(outer.utf8), options: .fragmentsAllowed) as? String,
            let answer = try? JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any] else { return [:] }
      return answer
    }
    func reloadPage() async {
      t.handle.reload(ignoringCache: false)
      _ = await waitLoaded(t.handle)
    }

    let blocked = await ask("read")
    check("tpc-blocked-by-default", set == 1 && blocked["cookie"] as? Bool == false, "set \(set), frame \(blocked)")
    let refusedBefore = harness.storageAccessRefusals.count
    let noClick = await ask("rsa")
    let refused = await waitUntil(3) { self.harness.storageAccessRefusals.count > refusedBefore }
    let refusal = harness.storageAccessRefusals.last
    check("tpc-refused-without-click-reported",
          noClick["rsa"] as? String == "denied" && refused && refusal?.site == embeddedSite && refusal?.topLevelSite == topLevelSite
            && refusal?.reason == .noClick,
          "frame \(noClick), signal \(String(describing: refusal))")

    // A pop-up opened without a click: a click in it grants nothing.
    let quiet = harness.childOpens.count
    _ = await eval(t.handle, "openPopup('\(altFixture("basic.html").absoluteString)')")
    if await waitUntil(6, { self.harness.childOpens.count > quiet }), let popup = harness.childOpens.last?.child {
      _ = await waitLoaded(popup)
      _ = await eval(popup, "document.body.click(); true", gesture: true)
      await sleepSeconds(1)
      check("tpc-popup-without-click-no-grant", engine.storageAccessGrants(onSite: page, profile: .shared).isEmpty,
            "grants \(engine.storageAccessGrants(onSite: page, profile: .shared))")
      popup.close(force: true)
      _ = await waitUntil(5) { self.harness.closedIDs.contains(popup.id) }
    } else {
      check("tpc-popup-without-click-no-grant", false, "no pop-up opened")
    }

    // A page of its own a click opened (not a pop-up window): a click in it grants nothing, though it shows localhost.
    // window.open without a window's features, then a target=_blank link.
    for (name, way, open) in [("tpc-tab-opened-by-click-no-grant", "window.open without features", { _ = await self.eval(t.handle, "openTab('\(self.altFixture("basic.html").absoluteString)')", gesture: true) }),
                        ("tpc-link-opened-page-no-grant", "a target=_blank link", {
                          _ = await self.eval(t.handle, "setLink('\(self.altFixture("basic.html").absoluteString)')")
                          await self.clickElement(t.handle, "#tl")
                        })] as [(String, String, () async -> Void)] {
      let opens = harness.childOpens.count
      await open()
      if await waitUntil(6, { self.harness.childOpens.count > opens }), let opened = harness.childOpens.last {
        _ = await waitLoaded(opened.child)
        _ = await eval(opened.child, "document.body.click(); true", gesture: true)
        await sleepSeconds(1)
        check(name, opened.disposition != .newPopup && engine.storageAccessGrants(onSite: page, profile: .shared).isEmpty,
              "\(way): \(opened.disposition), grants \(engine.storageAccessGrants(onSite: page, profile: .shared))")
        opened.child.close(force: true)
        _ = await waitUntil(5) { self.harness.closedIDs.contains(opened.child.id) }
      } else {
        check(name, false, "\(way): no page opened")
      }
    }

    // The login pop-up rule: opened by a click, then a click in it while it shows localhost.
    func grants() -> [StorageAccessGrant] { engine.storageAccessGrants(onSite: page, profile: .shared) }
    /// A pop-up opened by a click on the page, at `url`, loaded.
    func clickOpenedPopup(_ url: URL) async -> (any BrowserHandle)? {
      let opens = harness.childOpens.count
      _ = await eval(t.handle, "openPopup('\(url.absoluteString)')", gesture: true)
      guard await waitUntil(6, { self.harness.childOpens.count > opens }), let popup = harness.childOpens.last?.child else { return nil }
      _ = await waitLoaded(popup)
      return popup
    }
    func closed(_ popup: any BrowserHandle) async -> Bool { await waitUntil(5) { self.harness.closedIDs.contains(popup.id) } }

    let signalsBefore = harness.storageAccessGrantSignals.count
    guard let popup = await clickOpenedPopup(altFixture("basic.html")) else {
      check("tpc-popup-grant", false, "no pop-up opened")
      harness.closeTab(t)
      return
    }
    let noGrantYet = grants().isEmpty
    _ = await eval(popup, "document.body.click(); true", gesture: true)
    let granted = await waitUntil(5) { !grants().isEmpty }
    let grant = grants().first
    let days = (grant?.expires?.timeIntervalSinceNow ?? 0) / 86_400
    let signal = harness.storageAccessGrantSignals.count > signalsBefore ? harness.storageAccessGrantSignals.last : nil
    check("tpc-popup-grant",
          noGrantYet && granted && grant?.site == embeddedSite && days > 29.9 && days < 30.1
            && signal?.site == embeddedSite && signal?.topLevelSite == topLevelSite,
          "grant \(String(describing: grant)) (\(String(format: "%.2f", days)) days), signal \(String(describing: signal))")
    // A sign-in pop-up closes itself: the grant stays.
    _ = await eval(popup, "window.close(); true")
    let selfClosed = await closed(popup)
    await sleepSeconds(0.5)
    check("tpc-popup-closes-itself-keeps-grant", selfClosed && grants().first?.site == embeddedSite,
          "closed \(selfClosed), grants \(grants())")

    let afterGrant = await ask("rsa")
    check("tpc-popup-grant-lets-frame-in", afterGrant["rsa"] as? String == "ok" && afterGrant["cookie"] as? Bool == true,
          "frame \(afterGrant)")

    // A grant there before the pop-up (only extended by its click) stays when the app closes the pop-up.
    if let extending = await clickOpenedPopup(altFixture("basic.html")) {
      _ = await eval(extending, "document.body.click(); true", gesture: true)
      await sleepSeconds(0.5)
      extending.close(force: true)
      let wasClosed = await closed(extending)
      await sleepSeconds(0.5)
      check("tpc-popup-extended-grant-stays", wasClosed && grants().first?.site == embeddedSite, "grants \(grants())")
    } else {
      check("tpc-popup-extended-grant-stays", false, "no pop-up opened")
    }

    let revoked = engine.revokeStorageAccess(for: embeddedSite, onSite: page, profile: .shared)
    await reloadPage()
    let afterRevoke = await ask("rsa")
    check("tpc-grant-removed", revoked && engine.storageAccessGrants(onSite: page, profile: .shared).isEmpty
            && afterRevoke["rsa"] as? String == "denied" && afterRevoke["cookie"] as? Bool == false,
          "revoked \(revoked), frame \(afterRevoke)")

    // A pop-up the person closes (the app closes it) before it went back to the opener's site: the grant it made goes.
    if let ad = await clickOpenedPopup(altFixture("basic.html")) {
      _ = await eval(ad, "document.body.click(); true", gesture: true)
      let made = await waitUntil(5) { !grants().isEmpty }
      ad.close(force: true)
      let wasClosed = await closed(ad)
      let gone = await waitUntil(3) { grants().isEmpty }
      check("tpc-popup-closed-by-person-removes-grant", made && wasClosed && gone, "made \(made), grants \(grants())")
    } else {
      check("tpc-popup-closed-by-person-removes-grant", false, "no pop-up opened")
    }
    // One that went back to the opener's site after the click (an OAuth callback) finished like a sign-in: it stays.
    if let oauth = await clickOpenedPopup(altFixture("basic.html")) {
      _ = await eval(oauth, "document.body.click(); true", gesture: true)
      let made = await waitUntil(5) { !grants().isEmpty }
      oauth.load(fixture("basic2.html"))
      _ = await waitLoaded(oauth)
      oauth.close(force: true)
      let wasClosed = await closed(oauth)
      await sleepSeconds(0.5)
      check("tpc-popup-back-on-opener-keeps-grant", made && wasClosed && grants().first?.site == embeddedSite,
            "made \(made), grants \(grants())")
      _ = engine.revokeStorageAccess(for: embeddedSite, onSite: page, profile: .shared)
    } else {
      check("tpc-popup-back-on-opener-keeps-grant", false, "no pop-up opened")
    }
    // A pop-up a click in the embedded frame opened (Google's sign-in button is a google.com frame on the site): the
    // grant is on the top-level page's site, not on the frame's (the frame's would make it localhost on localhost: none).
    let fromFrameOpens = harness.childOpens.count
    _ = await ask("arm \(altFixture("basic.html").absoluteString)")
    await clickElement(t.handle, "#f")
    if await waitUntil(6, { self.harness.childOpens.count > fromFrameOpens }), let fromFrame = harness.childOpens.last?.child {
      _ = await waitLoaded(fromFrame)
      _ = await eval(fromFrame, "document.body.click(); true", gesture: true)
      let made = await waitUntil(5) { !grants().isEmpty }
      _ = await eval(fromFrame, "window.close(); true")
      let wasClosed = await closed(fromFrame)
      check("tpc-popup-from-frame-grant-on-top-level-site", made && wasClosed && grants().first?.site == embeddedSite,
            "made \(made), closed \(wasClosed), grants on \(topLevelSite) \(grants())")
      _ = engine.revokeStorageAccess(for: embeddedSite, onSite: page, profile: .shared)
    } else {
      check("tpc-popup-from-frame-grant-on-top-level-site", false, "no pop-up opened from the frame")
    }

    // "Allow on this site" (Chrome's user bypass): the frame sees its cookie without asking; reset blocks it again.
    let allowedSet = engine.setThirdPartyCookies(true, onSite: page, profile: .shared)
    await reloadPage()
    let allowed = await ask("read")
    check("tpc-site-allow",
          allowedSet && engine.areThirdPartyCookiesAllowed(onSite: page, profile: .shared)
            && engine.thirdPartyCookieSites(profile: .shared).contains(topLevelSite) && allowed["cookie"] as? Bool == true,
          "set \(allowedSet), sites \(engine.thirdPartyCookieSites(profile: .shared)), frame \(allowed)")
    let reset = engine.setThirdPartyCookies(false, onSite: page, profile: .shared)
    await reloadPage()
    let afterReset = await ask("read")
    check("tpc-site-reset", reset && !engine.areThirdPartyCookiesAllowed(onSite: page, profile: .shared)
            && afterReset["cookie"] as? Bool == false,
          "reset \(reset), frame \(afterReset)")
    harness.closeTab(t)
  }
  // MARK: cookieimport (docs/cookies.md: WebKit store → model → Chromium, shared + isolated profile, read back)

  /// Synthetic SigmaOS container (one account store + one separate-cookies workspace store, written with
  /// `BinaryCookiesWriter`, the format WebKit reads) imported with the app's own `SigmaOSCookieImporter`; then pages on
  /// the fixture hosts must receive exactly the right cookies per profile, and `allCookies` must return them with
  /// their attributes.
  func suiteCookieImport() async {
    let now = Date()
    let day: TimeInterval = 86_400
    let ip = fixtures.host ?? "127.0.0.1"
    let alt = altFixtures.host ?? "localhost"
    let user = UUID()
    let workspace = UUID()
    let isolated = ProfileKind.isolated(id: workspace.uuidString)
    let oldCreation = now - 730 * day
    func record(_ name: String, _ domain: String, path: String = "/", secure: Bool = false, httpOnly: Bool = false,
                sameSite: CookieRecord.SameSite = .lax, expires: Date? = nil, created: Date? = nil, priority: CookieRecord.Priority = .medium) -> CookieRecord {
      CookieRecord(domain: domain, name: name, path: path, value: "v-\(name)", isSecure: secure, isHTTPOnly: httpOnly, sameSite: sameSite,
                   expiresDate: expires ?? now + day, creationDate: created ?? now - 3600, lastAccessDate: now - 60, priority: priority)
    }
    let sharedStore = [
      record("s-host", ip),
      record("s-httponly", ip, httpOnly: true),
      record("s-path", ip, path: "/echo"),
      record("s-otherpath", ip, path: "/nope"),
      record("s-none-insecure", ip, sameSite: .none),
      record("s-unspecified", ip, sameSite: .unspecified),
      record("s-strict", ip, sameSite: .strict, priority: .high),
      record("s-old", ip, expires: now + 30 * day, created: oldCreation),
      record("s-expired", ip, expires: now - 3600),
      record("s-secure", ip, secure: true),
      record("__Host-s", ip, secure: true),
      record("s-alt", alt),
      record("s-domain", ".dew-import.test"),
      record("s-hostonly", "dew-import.test"),
      { var c = record("s-semicolon", ip); c.value = "a;b"; return c }(),
    ]
    let workspaceStore = [record("i-host", ip), record("i-alt", alt, httpOnly: true)]
    let container = output.appendingPathComponent("cookieimport-container/Data", isDirectory: true)
    try? FileManager.default.removeItem(at: container)
    func install(_ cookies: [CookieRecord], _ url: URL) {
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? BinaryCookiesWriter().encode(cookies, now: now).data.write(to: url)
    }
    install(sharedStore, SigmaOSStoreLocator.defaultCookieFileURL(containerDataDirectory: container, userID: user))
    install(workspaceStore, SigmaOSStoreLocator.workspaceCookieFileURL(containerDataDirectory: container, userID: user, workspaceID: workspace))

    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user,
                                            sigmaOSWorkspaces: [SigmaOSWorkspace(id: workspace, separateCookies: true)],
                                            libraryProfiles: [workspace: isolated])
    check("plan-profiles", plan.sources.map(\.profile) == [.shared, isolated], "\(plan.sources.map(\.profile))")
    let importStart = Date()
    let summary = await SigmaOSCookieImporter(engine: engine).run(plan, now: now)
    let importEnd = Date()
    let shared = summary.stores.first, iso = summary.stores.dropFirst().first
    check("import-counts", shared?.found == 15 && shared?.conversion.skippedExpired == 1 && shared?.conversion.skippedInvalid == 1
            && shared?.imported == 13 && shared?.rejectedByEngine == 0 && iso?.imported == 2 && summary.unreadableStores == 0,
          summary.description + " rejected=\(shared?.rejectedByEngine ?? -1)/\(iso?.rejectedByEngine ?? -1)")

    // What pages send and see: /echo returns the request head.
    func cookieNames(_ url: URL, profile: ProfileKind) async -> (header: Set<String>, document: Set<String>) {
      let tab = harness.newTab(url: url, profile: profile)
      _ = await waitLoaded(tab.handle)
      // evaluateJavaScript returns JSON: decode the strings.
      func decoded(_ json: String?) -> String {
        json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) as? String } ?? ""
      }
      let head = decoded(await eval(tab.handle, "document.body.innerText"))
      let doc = decoded(await eval(tab.handle, "document.cookie"))
      tab.handle.close(force: true)
      func names(_ line: String) -> Set<String> {
        Set(line.split(separator: ";").compactMap { $0.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty })
      }
      let cookieLine = head.components(separatedBy: "\n").first { $0.lowercased().hasPrefix("cookie:") }.map { String($0.dropFirst(7)) } ?? ""
      return (names(cookieLine), names(doc))
    }
    // Only this suite's cookies (the `cookies` suite shares the profile). Chromium treats loopback as a secure context:
    // Secure cookies are sent to http://127.0.0.1 too.
    func ours(_ names: Set<String>) -> Set<String> { names.filter { $0.hasPrefix("s-") || $0.hasPrefix("__Host-s") } }
    let secureNames: Set<String> = ["s-secure", "__Host-s"]
    let sharedIP = await cookieNames(fixture("echo"), profile: .shared)
    let expectedIP: Set<String> = ["s-host", "s-httponly", "s-path", "s-none-insecure", "s-unspecified", "s-strict", "s-old"]
    check("shared-ip-header", ours(sharedIP.header) == expectedIP.union(secureNames), "got \(ours(sharedIP.header).sorted())")
    check("shared-ip-document", ours(sharedIP.document) == expectedIP.union(secureNames).subtracting(["s-httponly"]), "got \(ours(sharedIP.document).sorted())")
    let sharedAlt = await cookieNames(altFixture("echo"), profile: .shared)
    check("shared-alt-header", sharedAlt.header == ["s-alt"], "got \(sharedAlt.header.sorted())")
    let isoIP = await cookieNames(fixture("echo"), profile: isolated)
    check("isolated-ip-header", isoIP.header == ["i-host"], "got \(isoIP.header.sorted())")
    let isoAlt = await cookieNames(altFixture("echo"), profile: isolated)
    check("isolated-alt-header", isoAlt.header == ["i-alt"] && isoAlt.document.isEmpty, "got \(isoAlt.header.sorted()) doc=\(isoAlt.document.sorted())")

    // Chromium → model: every attribute comes back.
    let back = await engine.allCookies(profile: .shared)
    let byName = Dictionary(back.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    func near(_ a: Date?, _ b: Date?, _ tolerance: TimeInterval = 0.001) -> Bool {
      guard let a, let b else { return a == nil && b == nil }
      return abs(a.timeIntervalSince(b)) <= tolerance
    }
    let source = Dictionary(sharedStore.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    var mismatches: [String] = []
    for name in expectedIP.union(["s-otherpath", "s-alt", "s-domain", "s-hostonly"]).union(secureNames) {
      guard let got = byName[name], let want = source[name] else { mismatches.append("\(name): missing"); continue }
      let wantSameSite: CookieRecord.SameSite = want.sameSite == .none && !want.isSecure ? .unspecified : want.sameSite
      var problems: [String] = []
      if got.domain != want.domain { problems.append("domain \(got.domain)") }
      if got.path != want.path { problems.append("path \(got.path)") }
      if got.value != want.value { problems.append("value") }
      if got.isSecure != want.isSecure || got.isHTTPOnly != want.isHTTPOnly { problems.append("secure/httpOnly") }
      if got.sameSite != wantSameSite { problems.append("sameSite \(got.sameSite)") }
      if !near(got.expiresDate, want.expiresDate) { problems.append("expires Δ\(got.expiresDate.map { $0.timeIntervalSince(want.expiresDate!) } ?? .nan)") }
      // CEF's SetCookie passes no creation / last-access time to Chromium: they become the import time.
      if let created = got.creationDate, created < importStart - 1 || created > importEnd + 1 { problems.append("creation \(created.timeIntervalSince(importStart))") }
      if got.creationDate == nil { problems.append("no creation") }
      if !problems.isEmpty { mismatches.append("\(name): \(problems.joined(separator: ", "))") }
    }
    check("readback-attributes", mismatches.isEmpty, mismatches.isEmpty ? "\(back.count) cookies" : mismatches.joined(separator: "; "))
    let old = byName["s-old"]
    check("readback-lifetime", near(old?.expiresDate, now + 30 * day),
          "cookie created 730 days ago: expires in \(old?.expiresDate.map { $0.timeIntervalSince(now) / day } ?? .nan) days")
    let isoBack = Set(await engine.allCookies(profile: isolated).map(\.name))
    check("readback-no-leak", !back.contains { $0.name.hasPrefix("i-") } && isoBack == ["i-host", "i-alt"], "shared=\(back.count) isolated=\(isoBack.count)")
    // Domain vs host-only without a network: the cookies Chromium would send to a subdomain.
    let sub = await DewEngineBootstrap.cookies(engine, for: URL(string: "https://www.dew-import.test/")!).map(\.name)
    let apex = await DewEngineBootstrap.cookies(engine, for: URL(string: "https://dew-import.test/")!).map(\.name)
    check("domain-vs-host-only", Set(sub) == ["s-domain"] && Set(apex) == ["s-domain", "s-hostonly"], "sub=\(sub.sorted()) apex=\(apex.sorted())")

    // Idempotent: a second run keeps the profiles' cookies.
    let again = await SigmaOSCookieImporter(engine: engine).run(plan, now: now)
    check("reimport-skips-existing", again.imported == 0 && again.stores.first?.conversion.skippedExisting == 13, again.description)

    // Source scheme: which scheme the import URL uses matters only if Chromium binds cookies to it.
    let schemeProbe = [record("scheme-https", ip)]
    _ = await DewEngineBootstrap.importCookies(engine, schemeProbe, profile: .shared, scheme: "https")
    let probe = await cookieNames(fixture("echo"), profile: .shared)
    notes.append("cookieimport: non-Secure cookie imported via an https URL is sent to http://\(ip): \(probe.header.contains("scheme-https")) (false = scheme-bound cookies)")

    // Partitioned cookies: does CEF's cookie visitor report them (it has no partition key field)?
    let tab = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(tab.handle)
    let (_, err) = await DewEngineBootstrap.devTools(tab.handle, method: "Network.setCookie", params: """
      {"name":"p-partitioned","value":"1","url":"https://\(ip)/","secure":true,"sameSite":"None","partitionKey":{"topLevelSite":"https://example.com","hasCrossSiteAncestor":true}}
      """)
    let visible = await engine.allCookies(profile: .shared).contains { $0.name == "p-partitioned" }
    notes.append("cookieimport: CDP partitioned cookie set=\(err == nil) visibleToCEFVisitor=\(visible) (partition key not reported)")
    tab.handle.close(force: true)
  }

  // MARK: perf (M-E4)

  private func stats(_ xs: [Double]) -> [String: Double] {
    guard !xs.isEmpty else { return [:] }
    let s = xs.sorted()
    func q(_ p: Double) -> Double { s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))] }
    return ["n": Double(s.count), "p50": q(0.5), "p95": q(0.95), "max": s.last!, "mean": s.reduce(0, +) / Double(s.count)]
  }

  private func record(_ key: String, _ xs: [Double]) {
    for (k, v) in stats(xs) { metrics["perf.\(key).\(k)"] = v }
  }

  private func mb(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }

  /// Creation / first paint / switch latency / memory per tab / 100-browser create-close census / hidden-tab CPU.
  func suitePerf() async {
    let toolbar = (DewEngineBootstrap.diagnostics(engine)["chromeToolbar"] as? Bool) ?? false
    notes.append("perf: chromeToolbar=\(toolbar) (CTT_\(toolbar ? "LOCATION" : "NONE"))")
    // Warm-up (first browser pays process start-up).
    let warm = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(warm.handle)
    _ = await waitPixel(warm.handle, x: 200, y: 50, timeout: 5) { self.isBlue($0) }
    await sleepSeconds(1)
    let base = E2EProcess.snapshot()

    // 1. Creation → loaded → first paint (visible tab), 12 tabs, alternating fixtures.
    var created: [Double] = [], loaded: [Double] = [], painted: [Double] = [], reparent: [Double] = []
    var tabs: [HarnessTab] = [warm]
    for i in 0..<12 {
      let blue = i % 2 == 0
      let t0 = Date()
      let t = harness.newTab(url: fixture(blue ? "basic.html" : "basic2.html"))
      created.append(Date().timeIntervalSince(t0) * 1000)
      _ = await waitLoaded(t.handle)
      loaded.append(Date().timeIntervalSince(t0) * 1000)
      if await waitPixel(t.handle, x: 200, y: 50, timeout: 5, { blue ? self.isBlue($0) : self.isGreen($0) }) != nil {
        painted.append(Date().timeIntervalSince(t0) * 1000)
      }
      if let r = DewEngineBootstrap.diagnostics(t.handle)["reparentMs"] as? Double, r >= 0 { reparent.append(r) }
      tabs.append(t)
    }
    record("createCallMs", created)
    record("createToLoadedMs", loaded)
    record("createToFirstPaintMs", painted)
    record("createToReparentMs", reparent)
    check("perf-first-paint", painted.count == 12, "painted \(painted.count)/12 p50=\(stats(painted)["p50"] ?? -1) ms")

    // 2. Switch latency: selectTab → the right color on screen.
    var switches: [Double] = []
    for i in 0..<20 {
      let t = tabs[1 + (i % 2)]
      let blue = (i % 2) == 0
      let t0 = Date()
      harness.selectTab(t)
      if await waitPixel(t.handle, x: 200, y: 50, timeout: 3, { blue ? self.isBlue($0) : self.isGreen($0) }) != nil {
        switches.append(Date().timeIntervalSince(t0) * 1000)
      }
    }
    record("switchToPaintMs", switches)
    check("perf-switch", switches.count == 20, "switched \(switches.count)/20 p50=\(stats(switches)["p50"] ?? -1) p95=\(stats(switches)["p95"] ?? -1) ms")

    // 3. Memory per tab (13 loaded tabs, one visible).
    await sleepSeconds(2)
    let after = E2EProcess.snapshot()
    let perTab = (Double(after.footprintBytes) - Double(base.footprintBytes)) / 12 / 1_048_576
    metrics["perf.memory.baseFootprintMB"] = mb(base.footprintBytes)
    metrics["perf.memory.13TabsFootprintMB"] = mb(after.footprintBytes)
    metrics["perf.memory.perTabFootprintMB"] = perTab
    metrics["perf.memory.helpers13Tabs"] = Double(after.helperCount)
    metrics["perf.memory.browserProcessFootprintMB"] = mb(after.processes.first { $0.pid == getpid() }?.footprintBytes ?? 0)
    notes.append("perf: memory base \(Int(mb(base.footprintBytes))) MB → 13 tabs \(Int(mb(after.footprintBytes))) MB (\(String(format: "%.1f", perTab)) MB/tab, \(after.helperCount) helpers)")

    // 4. Hidden-tab CPU: a busy page visible vs hidden (all helpers + browser process).
    let busy = harness.newTab(url: fixture("busy.html"))
    _ = await waitLoaded(busy.handle)
    await sleepSeconds(1)
    func cpu(over s: TimeInterval) async -> Double {
      let a = E2EProcess.snapshot()
      await sleepSeconds(s)
      let b = E2EProcess.snapshot()
      return Double(b.cpuNs &- a.cpuNs) / 1e9 / s * 100  // % of one core
    }
    let visibleCPU = await cpu(over: 3)
    harness.selectTab(tabs[1])
    await sleepSeconds(1)
    let hiddenCPU = await cpu(over: 3)
    busy.handle.close(force: true)
    await sleepSeconds(1)
    let idleCPU = await cpu(over: 3)
    metrics["perf.cpu.busyVisiblePct"] = visibleCPU
    metrics["perf.cpu.busyHiddenPct"] = hiddenCPU
    metrics["perf.cpu.idle13TabsPct"] = idleCPU
    check("perf-hidden-tab-throttled", hiddenCPU < visibleCPU * 0.6, String(format: "visible %.1f%% hidden %.1f%% idle %.1f%% (one core)", visibleCPU, hiddenCPU, idleCPU))

    // 5. 100 browsers created then closed: census and leak estimate.
    for t in tabs.dropFirst() { t.handle.close(force: true) }
    _ = await waitUntil(10) { self.harness.tabs.count <= 1 }
    await sleepSeconds(2)
    let before100 = E2EProcess.snapshot()
    let d0 = DewEngineBootstrap.diagnostics(engine)
    let windows0 = NSApp.windows.count
    let t100 = Date()
    var bulk: [any BrowserHandle] = []
    for _ in 0..<100 {
      bulk.append(engine.createBrowser(BrowserConfig(initialURL: fixture("basic2.html"), profile: .shared)))
    }
    let createAllMs = Date().timeIntervalSince(t100) * 1000
    _ = await waitUntil(60) { bulk.allSatisfy { !$0.state.isLoading && $0.state.url != nil } }
    let loadAllMs = Date().timeIntervalSince(t100) * 1000
    let peak = E2EProcess.snapshot()
    let dPeak = DewEngineBootstrap.diagnostics(engine)
    let tClose = Date()
    for b in bulk { b.close(force: true) }
    let closed = await waitUntil(30) { ((DewEngineBootstrap.diagnostics(self.engine)["liveCefBrowsers"] as? Int) ?? 999) <= ((d0["liveCefBrowsers"] as? Int) ?? 0) }
    let closeAllMs = Date().timeIntervalSince(tClose) * 1000
    bulk.removeAll()
    await sleepSeconds(3)
    let after100 = E2EProcess.snapshot()
    let d1 = DewEngineBootstrap.diagnostics(engine)
    metrics["perf.bulk100.createCallsMs"] = createAllMs
    metrics["perf.bulk100.allLoadedMs"] = loadAllMs
    metrics["perf.bulk100.closeAllMs"] = closeAllMs
    metrics["perf.bulk100.peakFootprintMB"] = mb(peak.footprintBytes)
    metrics["perf.bulk100.peakHelpers"] = Double(peak.helperCount)
    metrics["perf.bulk100.leakFootprintMB"] = mb(after100.footprintBytes) - mb(before100.footprintBytes)
    let ghosts0 = d0["liveGhostCefWindows"] as? Int ?? -1, ghosts1 = d1["liveGhostCefWindows"] as? Int ?? -1
    check("perf-100-create-close-census", closed && ghosts1 == ghosts0 && (d1["browsers"] as? Int) == (d0["browsers"] as? Int) && NSApp.windows.count <= windows0 + 1,
          "live ghosts \(ghosts0)→peak \(dPeak["liveGhostCefWindows"] ?? "?")→\(ghosts1); browsers \(d0["browsers"] ?? "?")→\(d1["browsers"] ?? "?"); NSApp.windows \(windows0)→\(NSApp.windows.count); helpers \(before100.helperCount)→\(peak.helperCount)→\(after100.helperCount); footprint \(Int(mb(before100.footprintBytes)))→\(Int(mb(peak.footprintBytes)))→\(Int(mb(after100.footprintBytes))) MB")
  }
  // MARK: stress (pages still load after heavy stress)

  /// Creates N background browsers one by one (each must load), then checks that a new visible tab still loads and
  /// answers JavaScript; closes everything and checks again. N = SELFTEST_STRESS_N (default 120).
  func suiteStress() async {
    let n = Int(ProcessInfo.processInfo.environment["SELFTEST_STRESS_N"] ?? "") ?? 120
    var handles: [HarnessTab] = []
    var loadMs: [Double] = []
    var stall: String?
    let t0all = Date()
    func diag() -> String {
      let d = DewEngineBootstrap.diagnostics(engine)
      let snap = E2EProcess.snapshot()
      return "fds=\(d["openFds"] ?? "?")/\(d["fdLimit"] ?? "?") helpers=\(snap.helperCount) cef=\(d["liveCefBrowsers"] ?? "?") ghosts=\(d["liveGhostCefWindows"] ?? "?") pump=\(d["pumpWorkCount"] ?? "?") footprint=\(Int(mb(snap.footprintBytes)))MB"
    }
    for i in 0..<n {
      let t0 = Date()
      let t = harness.newTab(url: fixture(i % 3 == 0 ? "busy.html?s=\(i)" : "basic2.html?s=\(i)"), select: false)
      handles.append(t)
      let ok = await waitLoaded(t.handle, timeout: 20)
      loadMs.append(Date().timeIntervalSince(t0) * 1000)
      if !ok {
        stall = "tab \(i) never finished loading (url=\(t.handle.state.url?.absoluteString ?? "nil") loading=\(t.handle.state.isLoading)) \(diag())"
        break
      }
      if i % 20 == 19 { progress("stress: \(i + 1) tabs, last load \(Int(loadMs.last ?? 0)) ms, \(diag())") }
    }
    record("stress.loadMs", loadMs)
    metrics["stress.tabs"] = Double(handles.count)
    metrics["stress.totalSeconds"] = Date().timeIntervalSince(t0all)
    check("stress-\(n)-tabs-load", stall == nil, stall ?? "all \(n) loaded; p50 \(Int(stats(loadMs)["p50"] ?? -1)) ms p95 \(Int(stats(loadMs)["p95"] ?? -1)) ms max \(Int(stats(loadMs)["max"] ?? -1)) ms; \(diag())")
    // Diagnostics: background visibility, main-thread latency, a 3 s sample of the app.
    var vis: [String] = []
    for t in handles.prefix(3) { vis.append(await eval(t.handle, "document.visibilityState") ?? "nil") }
    let l0 = Date()
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { c.resume() } }
    let mainLatency = Date().timeIntervalSince(l0) * 1000
    notes.append("stress: background visibility \(vis), main-queue latency \(Int(mainLatency)) ms")
    metrics["stress.mainQueueLatencyMs"] = mainLatency
    let sampleURL = output.appendingPathComponent("stress-sample.txt")
    let sampler = Process()
    sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sampler.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "-mayDie", "-file", sampleURL.path]
    try? sampler.run()
    await sleepSeconds(3.5)
    artifacts.append(sampleURL.lastPathComponent)
    check("stress-background-hidden", vis.allSatisfy { $0 == "\"hidden\"" }, "visibilityState of the first background tabs: \(vis)")
    // A new visible tab after the stress: loads, paints, answers JS.
    let fresh = harness.newTab(url: fixture("basic.html?fresh=1"))
    let loaded = await waitLoaded(fresh.handle, timeout: 15)
    let js = await eval(fresh.handle, "6 * 7")
    let paint = await waitPixel(fresh.handle, x: 200, y: 50, timeout: 5) { self.isBlue($0) }
    let snap = await fresh.handle.captureSnapshot()
    let fd = DewEngineBootstrap.diagnostics(fresh.handle)
    check("stress-new-tab-after", loaded && js == "42" && paint != nil, "loaded=\(loaded) js=\(js ?? "nil") paint=\(paint.map { "\(Int($0)) ms" } ?? "none") cdpSnapshot=\(snap.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "nil") ghostVisible=\(fd["ghostWindowVisible"] ?? "?") reparented=\(fd["reparented"] ?? "?") \(diag())")
    _ = capture("stress-fresh")
    // Close everything; a new tab still works and the census returns to baseline.
    let tClose = Date()
    for t in handles { t.handle.close(force: true) }
    let closeSampleURL = output.appendingPathComponent("stress-close-sample.txt")
    let closeSampler = Process()
    closeSampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    closeSampler.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "4", "-mayDie", "-file", closeSampleURL.path]
    try? closeSampler.run()
    let closed = await waitUntil(90) { ((DewEngineBootstrap.diagnostics(self.engine)["liveCefBrowsers"] as? Int) ?? 999) <= 3 }
    metrics["stress.closeAllMs"] = Date().timeIntervalSince(tClose) * 1000
    notes.append("stress: close-all \(Int(Date().timeIntervalSince(tClose) * 1000)) ms closed=\(closed) \(diag())")
    await sleepSeconds(2)
    let again = harness.newTab(url: fixture("basic2.html?again=1"))
    let loaded2 = await waitLoaded(again.handle, timeout: 15)
    let js2 = await eval(again.handle, "6 * 7")
    check("stress-after-close-all", closed && loaded2 && js2 == "42", "closed=\(closed) loaded=\(loaded2) js=\(js2 ?? "nil") \(diag())")
  }
  // MARK: memory (per-process footprint)

  /// Footprint per process type at idle (1 tab), 10 and 50 tabs. Run with SELFTEST_NO_INPROC_GPU=1 for the
  /// production process model (GPU process separate).
  func suiteMemory() async {
    func classify(_ p: E2EProcess.Sample) -> String {
      if p.pid == getpid() { return "main" }
      let n = p.name.lowercased()
      if n.contains("gpu") { return "gpu" }
      if n.contains("renderer") { return "renderer" }
      if n.contains("plugin") { return "plugin" }
      if n.contains("alerts") { return "alerts" }
      return "utility"
    }
    func breakdown(_ label: String) -> String {
      let snap = E2EProcess.snapshot()
      var byType: [String: (count: Int, mb: Double)] = [:]
      for p in snap.processes {
        let k = classify(p)
        let cur = byType[k] ?? (0, 0)
        byType[k] = (cur.count + 1, cur.mb + Double(p.footprintBytes) / 1_048_576)
      }
      for (k, v) in byType { metrics["memory.\(label).\(k).footprintMB"] = v.mb; metrics["memory.\(label).\(k).count"] = Double(v.count) }
      metrics["memory.\(label).totalFootprintMB"] = Double(snap.footprintBytes) / 1_048_576
      let rendererMBs = snap.processes.filter { classify($0) == "renderer" }.map { Double($0.footprintBytes) / 1_048_576 }.sorted()
      let text = byType.sorted { $0.value.mb > $1.value.mb }.map { "\($0.key)×\($0.value.count)=\(Int($0.value.mb))MB" }.joined(separator: " ")
      return "\(label): total \(Int(Double(snap.footprintBytes) / 1_048_576)) MB [\(text)] renderers min/max \(Int(rendererMBs.first ?? 0))/\(Int(rendererMBs.last ?? 0)) MB"
    }
    let first = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(first.handle)
    await sleepSeconds(6)  // extension management page warm-up + settle
    notes.append("memory " + breakdown("tabs1"))
    var tabs = [first]
    for i in 0..<9 { tabs.append(harness.newTab(url: fixture("basic2.html?m=\(i)"), select: false)) }
    for t in tabs { _ = await waitLoaded(t.handle) }
    await sleepSeconds(3)
    notes.append("memory " + breakdown("tabs10"))
    for i in 0..<40 { tabs.append(harness.newTab(url: fixture("basic2.html?n=\(i)"), select: false)) }
    for t in tabs { _ = await waitLoaded(t.handle) }
    await sleepSeconds(3)
    notes.append("memory " + breakdown("tabs50"))
    check("memory-measured", true, notes.filter { $0.hasPrefix("memory ") }.joined(separator: " | "))
  }
  // MARK: resize (host resize / window move must always reach the page)

  /// 20 × { move the live page into a 640×480 mini-window, back into the harness, then resize an E2E-style window }.
  /// Each step must change the page's innerWidth×innerHeight to the host view size within 3 s.
  func suiteResize() async {
    let n = Int(ProcessInfo.processInfo.environment["SELFTEST_RESIZE_N"] ?? "") ?? 20
    let t = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(t.handle)
    let keys = ["ghostFrame", "hostScreenFrame", "wcvFrame", "rwhvFrame", "rwhvSuperIsWcv", "rwhvWindowIsHost", "rwhvHidden",
                "wcvSubviews", "containerFrame", "hostViewFrame", "ghostWindowVisible", "reparented"]
    var failures: [String] = []
    var latencies: [Double] = []
    func expectSize(_ step: String, _ i: Int) async {
      let v = t.handle.view.bounds.size
      let want = "\"\(Int(v.width))x\(Int(v.height))\""
      let t0 = Date()
      let got = await evalWait(t.handle, "innerWidth + 'x' + innerHeight", equals: want, timeout: 3)
      if got == want {
        latencies.append(Date().timeIntervalSince(t0) * 1000)
        return
      }
      let d = DewEngineBootstrap.diagnostics(t.handle).filter { keys.contains($0.key) }
      let late = await evalWait(t.handle, "innerWidth + 'x' + innerHeight", equals: want, timeout: 3)
      failures.append("#\(i) \(step): page=\(got ?? "nil") want=\(want) late=\(late == want) \(d)")
    }
    for i in 0..<n {
      let mini = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      mini.isReleasedWhenClosed = false
      mini.makeKeyAndOrderFront(nil)
      t.handle.view.removeFromSuperview()
      t.handle.view.frame = mini.contentView!.bounds
      t.handle.view.autoresizingMask = [.width, .height]
      mini.contentView!.addSubview(t.handle.view)
      t.handle.setVisible(true)
      await expectSize("to-mini", i)
      harness.selectTab(t)  // back into the harness content host
      mini.orderOut(nil)
      await expectSize("back", i)
      let w = NSWindow(contentRect: NSRect(x: 150, y: 120, width: 1100, height: 760), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      let c = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
      c.wantsLayer = true
      c.autoresizingMask = [.width, .height]
      w.contentView = c
      t.handle.view.removeFromSuperview()
      t.handle.view.frame = c.bounds
      t.handle.view.autoresizingMask = [.width, .height]
      c.addSubview(t.handle.view)
      w.makeKeyAndOrderFront(nil)
      t.handle.setVisible(true)
      await expectSize("e2e-window", i)
      w.setContentSize(NSSize(width: 820 + CGFloat(i % 3) * 10, height: 600))
      await expectSize("e2e-resize", i)
      harness.selectTab(t)
      w.orderOut(nil)
      await expectSize("back2", i)
      mini.close(); w.close()
    }
    record("resize.latencyMs", latencies)
    check("resize-\(n)x-reaches-page", failures.isEmpty, failures.isEmpty ? "\(latencies.count) resizes, p50 \(Int(stats(latencies)["p50"] ?? -1)) ms max \(Int(stats(latencies)["max"] ?? -1)) ms" : "\(failures.count) failures: " + failures.prefix(4).joined(separator: " || "))
  }
  // MARK: gpumem (GPU process footprint per live browser; run with SELFTEST_NO_INPROC_GPU=1)

  func gpuProcessFootprintMB() -> Double {
    guard let pid = gpuProcessPID() else { return -1 }
    return Double(E2EProcess.sample(pid)?.footprintBytes ?? 0) / 1_048_576
  }

  func gpuProcessPID() -> Int32? {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-ax", "-o", "pid=,ppid=,command="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    try? ps.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    let me = getpid()
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("--type=gpu-process") {
      let parts = line.split(separator: " ", omittingEmptySubsequences: true)
      guard parts.count > 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]), ppid == me else { continue }
      return pid
    }
    return nil
  }

  /// SELFTEST_GPU_VMMAP=1: `vmmap -summary` of the GPU process (IOSurface / IOAccelerator regions) at a mark.
  func dumpGPUVMMap(_ label: String) {
    guard ProcessInfo.processInfo.environment["SELFTEST_GPU_VMMAP"] != nil, let pid = gpuProcessPID() else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
    p.arguments = ["\(pid)"]
    let out = output.appendingPathComponent("gpumem-vmmap-\(label).txt")
    FileManager.default.createFile(atPath: out.path, contents: nil)
    if let h = try? FileHandle(forWritingTo: out) {
      p.standardOutput = h
      p.standardError = h
      try? p.run()
      p.waitUntilExit()
      let vm = Process()
      vm.executableURL = URL(fileURLWithPath: "/usr/bin/vm_stat")
      vm.standardOutput = h
      try? vm.run()
      vm.waitUntilExit()
      try? h.close()
    }
  }

  /// GPU footprint: 1 visible tab; + N background tabs never shown; after showing each once; after idling; with two
  /// pages visible at once. N = SELFTEST_GPU_N (default 10).
  func suiteGPUMemory() async {
    let n = Int(ProcessInfo.processInfo.environment["SELFTEST_GPU_N"] ?? "") ?? 10
    var steps: [String] = []
    func mark(_ label: String) {
      let g = gpuProcessFootprintMB()
      metrics["gpumem.\(label)MB"] = g
      steps.append("\(label)=\(Int(g))")
      dumpGPUVMMap(label)
    }
    if ProcessInfo.processInfo.environment["SELFTEST_GPU_BIG"] != nil {
      harness.window.setContentSize(NSSize(width: 1800, height: 1130))  // the real-world run's main window
    }
    let env = ProcessInfo.processInfo.environment
    if let launchPage = env["SELFTEST_GPU_LAUNCH"] {
      // Launch transient: footprint of one page over time, from its first frame (double rAF after load).
      let tab = harness.newTab(url: fixture(launchPage == "1" ? "basic.html" : launchPage))
      _ = await waitLoaded(tab.handle, timeout: 30)
      _ = await eval(tab.handle, "new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(1))))")
      let t0 = Date()
      for s in [0.0, 1, 2, 5, 10, 15, 30, 60] {
        let wait = s - Date().timeIntervalSince(t0)
        if wait > 0 { await sleepSeconds(wait) }
        mark("launchAt\(Int(s))s")
      }
      check("gpumem-launch", true, steps.joined(separator: " ") + " page=\(tab.handle.state.url?.absoluteString ?? "?") view=\(tab.handle.view.bounds.size)")
      return
    }
    let first = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(first.handle)
    mark("oneVisibleAt0s")
    await sleepSeconds(5)
    mark("oneVisible")
    var tabs: [HarnessTab] = []
    let page = ProcessInfo.processInfo.environment["SELFTEST_GPU_PAGE"] ?? "colors.html"
    for i in 0..<n { tabs.append(harness.newTab(url: fixture(page.contains("?") ? "\(page)&g=\(i)" : "\(page)?g=\(i)"), select: false)) }
    for t in tabs { _ = await waitLoaded(t.handle) }
    await sleepSeconds(3)
    mark("plus\(n)NeverShown")
    for t in tabs {
      harness.selectTab(t)
      _ = await waitPixel(t.handle, x: 200, y: 50, timeout: 3) { _ in true }
      await sleepSeconds(0.3)
    }
    mark("lastShownVisible")
    harness.selectTab(first)
    await sleepSeconds(3)
    mark("allShownThenHidden")
    await sleepSeconds(15)
    mark("hiddenAfter15s")
    if let long = Double(env["SELFTEST_GPU_LONG"] ?? "") {
      // FrameEvictionManager culls hidden frames older than 5 minutes every 5 minutes.
      await sleepSeconds(long)
      mark("hiddenAfter\(Int(long) + 15)s")
    }
    if ProcessInfo.processInfo.environment["SELFTEST_GPU_PRESSURE"] != nil {
      _ = await DewEngineBootstrap.devTools(first.handle, method: "Memory.simulatePressureNotification", params: "{\"level\":\"critical\"}")
      await sleepSeconds(3)
      mark("afterCriticalPressure")
    }
    // Second visible page in its own window (mini-window).
    let mini = NSWindow(contentRect: NSRect(x: 240, y: 200, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    mini.isReleasedWhenClosed = false
    let t2 = tabs[0]
    t2.handle.view.removeFromSuperview()
    t2.handle.view.frame = mini.contentView!.bounds
    mini.contentView!.addSubview(t2.handle.view)
    mini.orderFront(nil)
    t2.handle.setVisible(true)
    await sleepSeconds(3)
    mark("twoVisible")
    t2.handle.setVisible(false)
    mini.orderOut(nil)
    for t in tabs { t.handle.close(force: true) }
    await sleepSeconds(4)
    mark("afterClosingN")
    let d = DewEngineBootstrap.diagnostics(first.handle)
    check("gpumem-measured", true, steps.joined(separator: " ") + " ghostFrame=\(d["ghostFrame"] ?? "?")")
  }
}

/// Samples every AppKit window each ~1 ms (main run loop, common modes) and records any Chromium window that is not
/// one of `exclude` while it is on screen with alpha > 0, on screen accepting mouse events, or key — i.e. a window
/// the user could see or click or type into. Also records the host window losing key.
@MainActor
final class ForeignWindowSampler {
  private let exclude: [NSWindow]
  /// Only what a person would see: a window's alpha above 0.05, in AppKit or the window server (Chromium's modal
  /// animations set the window server's directly); key and mouse aren't sampled.
  private let seenOnly: Bool
  private var timer: Timer?
  private var observers: [NSObjectProtocol] = []
  private(set) var problems: [String] = []
  private(set) var samples = 0
  private let t0 = Date()
  init(exclude: [NSWindow], seenOnly: Bool = false) {
    self.exclude = exclude
    self.seenOnly = seenOnly
  }

  func start() {
    let t = Timer(timeInterval: 0.001, repeats: true) { _ in MainActor.assumeIsolated { self.sample() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    if seenOnly { return }
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { n in
      let id = n.object.map { ObjectIdentifier($0 as AnyObject) }
      MainActor.assumeIsolated {
        guard let id, let w = NSApp.windows.first(where: { ObjectIdentifier($0) == id }), !self.exclude.contains(where: { $0 === w }),
              w.className.contains("NativeWidget") || DewEngineBootstrap.isGhostWindow(w) else { return }  // Chromium windows only
        self.note("became key: \(w.className)")
      }
    })
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    for o in observers { NotificationCenter.default.removeObserver(o) }
    observers = []
  }

  private func note(_ s: String) {
    let line = String(format: "+%.0f ms ", Date().timeIntervalSince(t0) * 1000) + s
    if problems.last?.hasSuffix(s) != true { problems.append(line) }
  }

  private func sample() {
    samples += 1
    // Chromium's widget windows (NativeWidgetMacNSWindow and subclasses such as BrowserNativeWidgetWindow) and ghosts.
    for w in NSApp.windows where w.isVisible && !exclude.contains(where: { $0 === w }) &&
      (w.className.contains("NativeWidget") || DewEngineBootstrap.isGhostWindow(w)) {
      if w.alphaValue > (seenOnly ? 0.05 : 0.01) { note("visible alpha=\(w.alphaValue) \(w.className) ghost=\(DewEngineBootstrap.isGhostWindow(w)) frame=\(w.frame)") }
      if seenOnly {
        // The window server's own alpha for it, which is what's on screen: checked every 10 samples (the list costs more).
        if samples % 10 == 0, let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(w.windowNumber)) as? [[String: Any]])?.first,
           let a = info[kCGWindowAlpha as String] as? Double {
          if a > 0.05 { note("window server alpha=\(a) (window \(w.alphaValue)) \(w.className) frame=\(w.frame)") }
        }
        continue
      }
      if !w.ignoresMouseEvents { note("visible, accepts mouse \(w.className) ghost=\(DewEngineBootstrap.isGhostWindow(w)) alpha=\(w.alphaValue)") }
      if w.isKeyWindow { note("key \(w.className) ghost=\(DewEngineBootstrap.isGhostWindow(w))") }
    }
  }
}

// MARK: hostloop — the hosted browser (how the Dew UI embeds BrowserHandle.view), repeated

extension SelfTestRunner {
  /// Repeats the smoke `host-swiftui` sequence SELFTEST_HOST_N times (default 50) per variant (SELFTEST_HOST_VARIANTS,
  /// comma-separated; default "swiftui"). Samples every ~1 ms: when the host view enters the window, when the ghost is
  /// on screen, and when the page is visible at the host's size. Variants: swiftui (smoke order), load-first (load
  /// before the window is shown), visible-first (setVisible/activate before show), hosting-after-show (the host view
  /// set as content view after the window is on screen).
  func suiteHostLoop() async {
    let env = ProcessInfo.processInfo.environment
    let n = Int(env["SELFTEST_HOST_N"] ?? "") ?? 50
    let variants = (env["SELFTEST_HOST_VARIANTS"] ?? "swiftui").split(separator: ",").map(String.init)
    for variant in variants {
      var failures: [String] = []
      var attach: [Double] = [], shown: [Double] = [], visible: [Double] = [], lateAttach = 0, oldCheckFails = 0
      for i in 0..<n {
        let w = NSWindow(contentRect: NSRect(x: 220, y: 180, width: 700, height: 460), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Self-test hostloop \(variant) \(i)"
        let handle = engine.createBrowser(BrowserConfig(initialURL: nil, profile: .shared))
        let probe = HarnessProbeDelegate()
        handle.delegate = probe
        let t0 = Date()
        let sampler = HostLoopSampler(handle: handle)
        sampler.start()
        let hosting = { w.contentView = selfTestHostView(handle.view) }
        var lateCheck: Double?
        switch variant {
        case "load-first":
          hosting()
          handle.load(fixture("basic.html"))
          _ = await waitLoaded(handle)
          w.makeKeyAndOrderFront(nil)
          handle.setVisible(true)
          handle.activate()
        case "visible-first":
          hosting()
          handle.setVisible(true)
          handle.activate()
          w.makeKeyAndOrderFront(nil)
          handle.load(fixture("basic.html"))
        case "hosting-after-show":
          w.makeKeyAndOrderFront(nil)
          hosting()
          handle.setVisible(true)
          handle.activate()
          handle.load(fixture("basic.html"))
        case "late-attach":  // the page loads (and is checked) before the host view goes in the window
          w.makeKeyAndOrderFront(nil)
          handle.setVisible(true)
          handle.activate()
          handle.load(fixture("basic.html"))
          _ = await waitLoaded(handle)
          lateCheck = await waitPixel(handle, x: 40, y: 40, timeout: 6, requireWindow: false) { self.isBlue($0) }
          hosting()
        default:  // smoke order
          hosting()
          w.makeKeyAndOrderFront(nil)
          handle.setVisible(true)
          handle.activate()
          handle.load(fixture("basic.html"))
        }
        let loaded = await waitLoaded(handle)
        let attachedAtLoad = handle.view.window != nil
        if !attachedAtLoad { lateAttach += 1 }
        // The old smoke check, kept to compare: waitPixel gives up at once when the host view has no window yet.
        if variant == "late-attach" ? lateCheck == nil : !attachedAtLoad { oldCheckFails += 1 }
        // The smoke check now: waits (bounded) for the host view to enter a window, then for the page's pixels.
        let paint = await waitPixel(handle, x: 40, y: 40, timeout: 6) { self.isBlue($0) }
        // The page must end up visible at the host's size without any further geometry change.
        let ok = await waitUntil(3, interval: 0.005) { sampler.tAttach != nil && sampler.tShown != nil }
        let page = await evalWait(handle, "document.visibilityState + ' ' + innerWidth + 'x' + innerHeight", equals: "\"visible 700x460\"", timeout: 3)
        let tVisible = Date().timeIntervalSince(t0) * 1000
        sampler.stop()
        let tAttach = sampler.tAttach, tShown = sampler.tShown
        if let a = tAttach { attach.append(a) }
        if let s = tShown { shown.append(s) }
        if page == "\"visible 700x460\"" { visible.append(tVisible) }
        if !(loaded && ok && page == "\"visible 700x460\"" && paint != nil) {
          let d = DewEngineBootstrap.diagnostics(handle)
          failures.append("#\(i) loaded=\(loaded) paint=\(paint.map { String(Int($0)) } ?? "none") attachMs=\(tAttach.map { String(Int($0)) } ?? "never") shownMs=\(tShown.map { String(Int($0)) } ?? "never") page=\(page ?? "nil") ghostFrame=\(d["ghostFrame"] ?? "?") host=\(d["hostScreenFrame"] ?? "?") view=\(handle.view.frame)")
          if failures.count == 1 {
            try? ("hostloop \(variant) #\(i): \(failures[0])\n" + DewEngineBootstrap.viewTreeDump(handle)).write(to: output.appendingPathComponent("hostloop-\(variant)-first-failure.txt"), atomically: true, encoding: .utf8)
          }
        }
        handle.close(force: true)
        w.orderOut(nil)
        w.close()
        _ = probe
        await sleepSeconds(0.05)
      }
      record("hostloop.\(variant).attachMs", attach)
      record("hostloop.\(variant).ghostShownMs", shown)
      metrics["hostloop.\(variant).attachedAfterLoad"] = Double(lateAttach)
      metrics["hostloop.\(variant).oldSmokeCheckWouldFail"] = Double(oldCheckFails)
      let st = stats(attach), ss = stats(shown)
      check("hostloop-\(variant)-\(n)x", failures.isEmpty,
            "\(n - failures.count)/\(n) painted and visible at host size; host view attached after the page loaded in \(lateAttach)/\(n) (old smoke check would fail \(oldCheckFails)/\(n)); attach p50/max \(Int(st["p50"] ?? -1))/\(Int(st["max"] ?? -1)) ms, ghost shown p50/max \(Int(ss["p50"] ?? -1))/\(Int(ss["max"] ?? -1)) ms" + (failures.isEmpty ? "" : " | " + failures.prefix(4).joined(separator: " || ")))
    }
    harness.window.makeKeyAndOrderFront(nil)
  }
}

/// Samples (~1 ms, common modes) when a browser's host view enters a window and when its ghost is on screen.
@MainActor final class HostLoopSampler {
  let handle: any BrowserHandle
  let t0 = Date()
  private(set) var tAttach: Double?
  private(set) var tShown: Double?
  private var timer: Timer?
  init(handle: any BrowserHandle) { self.handle = handle }
  func start() {
    let t = Timer(timeInterval: 0.001, repeats: true) { _ in MainActor.assumeIsolated { self.sample() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
  func stop() { timer?.invalidate(); timer = nil }
  private func sample() {
    let ms = Date().timeIntervalSince(t0) * 1000
    if tAttach == nil, handle.view.window != nil { tAttach = ms }
    if tShown == nil, (DewEngineBootstrap.diagnostics(handle)["ghostWindowVisible"] as? Bool) == true { tShown = ms }
  }
}

// MARK: chrometabs — tabs and windows Chrome creates itself

extension SelfTestRunner {
  var tabsProbeExtensionURL: URL { EngineHarness.fixturesRoot(harness.options).appendingPathComponent("tabs-probe") }

  /// The tabs-probe extension (loaded with --load-extension or unpacked here) and its control page in a Dew tab.
  func openTabsProbeControl() async -> (id: String, control: HarnessTab)? {
    let ext = engine.extensions
    var id = ext.installed.first(where: { $0.name == "Dew Tabs Probe" && $0.isEnabled })?.id
    if id == nil {
      do { id = try await ext.loadUnpacked(at: tabsProbeExtensionURL) } catch { notes.append("tabs-probe loadUnpacked: \(error)") }
    }
    guard let id, let url = URL(string: "chrome-extension://\(id)/control.html") else { return nil }
    let control = harness.newTab(url: url)
    _ = await waitLoaded(control.handle)
    let ready = await evalWait(control.handle, "typeof window.tabInfo", equals: "\"function\"", timeout: 5)
    return ready == "\"function\"" ? (id, control) : nil
  }

  struct ChromeTabResult {
    var handle: (any BrowserHandle)?
    var tabID: Int?
    var detail: [String] = []
    var ok = true
  }

  /// Runs `create` (returns the new tab's Chrome id when the API reports it), then checks that Chrome's tab became
  /// an adopted Dew browser: delivered to the app, loaded at `expect`, reparented, never visible/clickable/key
  /// as a Chrome window, tabs.onCreated fired, and (for http pages) the content script's sender.tab.id matches.
  func chromeTab(_ name: String, control: HarnessTab, expect: String, create: () async -> String?) async -> ChromeTabResult {
    var r = ChromeTabResult()
    let before = harness.unparented.count
    let sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    let returned = await create()
    r.tabID = returned.flatMap { Int($0) }
    let adopted = await waitUntil(8) { self.harness.unparented.count > before }
    guard adopted, let u = harness.unparented.last else {
      sampler.stop()
      r.ok = false
      r.detail.append("not delivered to the app (returned \(returned ?? "nil"))")
      return r
    }
    r.handle = u
    _ = await waitLoaded(u, timeout: 10)
    let loadedURL = await waitUntil(5) { (u.state.url?.absoluteString ?? "").contains(expect) }
    let reparented = await waitUntil(3) { (DewEngineBootstrap.diagnostics(u)["reparented"] as? Bool) == true }
    await sleepSeconds(0.3)
    sampler.stop()
    if !loadedURL { r.ok = false; r.detail.append("url=\(u.state.url?.absoluteString ?? "nil") (expected …\(expect))") }
    if !reparented { r.ok = false; r.detail.append("not reparented") }
    if !sampler.problems.isEmpty { r.ok = false; r.detail.append("chrome window: " + sampler.problems.prefix(3).joined(separator: "; ")) }
    if let tab = harness.tab(for: u) {
      let ui = await chromeUIHiddenCheck(u, tab: tab, control: control)
      if !ui.ok { r.ok = false; r.detail.append(ui.detail) }
    } else {
      r.ok = false
      r.detail.append("no Dew tab")
    }
    // Extension semantics.
    let created = await evalWait(control.handle, "events.some(e => e.ev === 'created' && (e.url || '').includes(\(jsString(expect))))", equals: "true", timeout: 4)
    if created != "true" { r.ok = false; r.detail.append("no tabs.onCreated") }
    if r.tabID == nil, let found = await eval(control.handle, "(events.filter(e => e.ev === 'created' && (e.url || '').includes(\(jsString(expect)))).pop() || {}).id") {
      r.tabID = Int(found)
    }
    if let id = r.tabID {
      let info = await eval(control.handle, "tabInfo(\(id)).then(i => JSON.stringify(i))") ?? "nil"
      r.detail.append("tab \(id) \(info.prefix(160))")
      let inQuery = await eval(control.handle, "queryHas(\(id))")
      if inQuery != "true" { r.ok = false; r.detail.append("tabs.query lacks \(id)") }
      if expect.hasPrefix("http") || u.state.url?.scheme == "http" {
        let hello = await evalWait(control.handle, "hellos.some(h => h.tabId === \(id))", equals: "true", timeout: 5)
        if hello != "true" {
          r.ok = false
          r.detail.append("sender.tab.id mismatch: \(await eval(control.handle, "JSON.stringify(hellos.slice(-3))") ?? "nil")")
        }
      }
    } else {
      r.ok = false
      r.detail.append("no tab id")
    }
    return r
  }

  /// Chrome's own UI around a Chrome-created tab (tab strip, toolbar, location bar, infobars) never shows in the page:
  /// shown, the web contents fill the Dew view exactly, and the top of a basic2.html page is the page's green, not
  /// Chrome's tab strip (0.0.41: the Claude extension's sign-in page under Chrome's tab strip and toolbar).
  func chromeUIHiddenCheck(_ u: any BrowserHandle, tab: HarnessTab, control: HarnessTab) async -> (ok: Bool, detail: String) {
    harness.selectTab(tab)
    defer { harness.selectTab(control) }
    return await chromeUIHiddenCheck(u)
  }

  /// The same, for the tab already shown.
  func chromeUIHiddenCheck(_ u: any BrowserHandle) async -> (ok: Bool, detail: String) {
    let filled = await waitUntil(3) { (DewEngineBootstrap.diagnostics(u)["webContentsFillHost"] as? Bool) == true }
    let d = DewEngineBootstrap.diagnostics(u)
    var problems: [String] = []
    if !filled {
      problems.append("Chrome's UI in the page: web contents \(d["webContentsInHost"] ?? "?") in the view \(NSStringFromRect(u.view.bounds)), inset top \(d["foreignInsetTop"] ?? "?")")
    }
    // With patch 0019 Chrome's window has no UI around the web contents at all: the insets are 0 from the first
    // layout on and never change.
    if noChromeTopUIPatchApplied {
      let firstZero = d["foreignInsetsFirstZero"] as? Bool ?? false
      let maxTop = d["foreignInsetMaxTop"] as? Double ?? -1
      let updates = d["foreignInsetUpdates"] as? Int ?? -1
      if !firstZero || maxTop != 0 || updates != 0 {
        problems.append("Chrome's window has UI around the web contents (patch 0019): first insets \(d["foreignInsetsFirst"] ?? "?"), now \(d["foreignInsets"] ?? "?"), largest top \(maxTop), updates \(updates)")
      }
    }
    if u.state.url?.lastPathComponent == "basic2.html" {
      let top = await waitPixel(u, x: max(10, u.view.bounds.width - 40), y: 3, timeout: 3) { self.isGreen($0) }
      if top == nil {
        let c = u.view.window.flatMap { w in WindowCapture.capture(w).flatMap { WindowCapture.pixel($0, in: w, at: self.windowPoint(u, x: max(10, u.view.bounds.width - 40), y: 3)) } }
        problems.append("top of the page isn't the page: \(c.map { String(describing: $0) } ?? "no capture")")
      }
    }
    return (problems.isEmpty, problems.isEmpty ? "Chrome UI hidden (insets \(d["foreignInsets"] ?? "?"), first \(d["foreignInsetsFirst"] ?? "?"), updates \(d["foreignInsetUpdates"] ?? "?"))" : problems.joined(separator: "; "))
  }

  /// Moves the mouse onto `selector` (CDP input, no real pointer) for 1.5 s and back off: no Chromium window may become
  /// visible (Chrome's status bubble is a separate widget window), and the app must get didHoverLink(url) then nil.
  func hoverLinkCheck(_ h: any BrowserHandle, selector: String) async -> (ok: Bool, detail: String) {
    let pos = await eval(h, "(() => { const r = document.querySelector(\(jsString(selector))).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()")
    let xy = (pos ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").compactMap { Double($0) }
    guard xy.count == 2 else { return (false, "no element \(selector): \(pos ?? "nil")") }
    let hrefJSON = await eval(h, "document.querySelector(\(jsString(selector))).href") ?? "null"
    let href = (try? JSONSerialization.jsonObject(with: Data(hrefJSON.utf8), options: .fragmentsAllowed) as? String) ?? hrefJSON
    let before = harness.hoveredLinks.count
    let sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    _ = await DewEngineBootstrap.devTools(h, method: "Input.dispatchMouseEvent", params: "{\"type\":\"mouseMoved\",\"x\":\(xy[0]),\"y\":\(xy[1])}")
    let hovered = await waitUntil(3) { self.harness.hoveredLinks.dropFirst(before).contains { $0 != nil } }
    await sleepSeconds(1.5)
    _ = await DewEngineBootstrap.devTools(h, method: "Input.dispatchMouseEvent", params: "{\"type\":\"mouseMoved\",\"x\":3,\"y\":3}")
    let left = await waitUntil(3) { self.harness.hoveredLinks.last.map { $0 == nil } ?? false }
    await sleepSeconds(0.5)
    sampler.stop()
    let links = harness.hoveredLinks.dropFirst(before).map { $0?.absoluteString ?? "nil" }
    let urlOK = links.contains { $0 == href }
    return (hovered && left && urlOK && sampler.problems.isEmpty,
            "didHoverLink=\(links.prefix(4)) (href \(href)) left=\(left) samples=\(sampler.samples) chromeWindow=\(sampler.problems.prefix(3))")
  }

  /// Visible Chromium widget windows that are child windows of a ghost (bubbles, overlays, tab-modal dialogs), hidden
  /// by the engine or not.
  func chromeWidgetChildren() -> [NSWindow] {
    NSApp.windows.filter { w in
      w.isVisible && w.className.contains("NativeWidget") && !DewEngineBootstrap.isGhostWindow(w) &&
        w.parent.map { DewEngineBootstrap.isGhostWindow($0) } == true
    }
  }

  func chromeWidgetChildCount() -> Int { chromeWidgetChildren().count }

  /// How the engine placed the child windows reaching into an adopted window's hidden Chrome UI.
  func chromeUIWindowCounts(_ h: any BrowserHandle) -> String {
    let d = DewEngineBootstrap.diagnostics(h)
    return "kept=\(d["chromeUIWindows.kept"] ?? "?") bubble=\(d["chromeUIWindows.bubble"] ?? "?") overlay=\(d["chromeUIWindows.overlay"] ?? "?")"
  }

  /// With patch 0019, a page in a window Chrome built itself (a popup or tab opened from a Chrome-created tab too) has
  /// no Chrome UI around it: insets 0 from the first layout, never changed. True without the patch, or for a Dew browser.
  func noChromeTopUI(_ h: any BrowserHandle) -> (ok: Bool, detail: String) {
    let d = DewEngineBootstrap.diagnostics(h)
    guard noChromeTopUIPatchApplied, d["foreignInsetsMeasured"] as? Bool == true else { return (true, "") }
    let ok = d["foreignInsetsFirstZero"] as? Bool == true && d["foreignInsetMaxTop"] as? Double == 0 && d["foreignInsetUpdates"] as? Int == 0
    return (ok, " insets first \(d["foreignInsetsFirst"] ?? "?") now \(d["foreignInsets"] ?? "?") updates \(d["foreignInsetUpdates"] ?? "?")")
  }

  /// chrome.windows / chrome.tabs on a Chrome-created tab's window: windows.get (type, one tab), tabs.query by window,
  /// tabs.update (a navigation the page follows), windows.update focused (resolves; no Chrome window shows or takes the
  /// keyboard).
  func extensionWindowAPIsCheck(_ u: any BrowserHandle, tabID: Int, control: HarnessTab, expectType: String) async -> (ok: Bool, detail: String) {
    let sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    let info = await eval(control.handle, "windowAPIs(\(tabID)).then(r => JSON.stringify(r))") ?? "nil"
    let moved = await waitUntil(5) { (u.state.url?.absoluteString ?? "").contains("#api-update") }
    await sleepSeconds(0.3)
    sampler.stop()
    let r = (try? JSONSerialization.jsonObject(with: Data(info.utf8), options: .fragmentsAllowed) as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    let ok = r["type"] as? String == expectType && r["tabs"] as? Int == 1 && r["queried"] as? Int == 1 && r["updated"] as? Bool == true &&
      r["focused"] as? Bool == true && moved && sampler.problems.isEmpty
    return (ok, "\(info.prefix(300)) followed=\(moved) chromeWindow=\(sampler.problems.prefix(3))")
  }

  func closeChromeTab(_ r: ChromeTabResult, control: HarnessTab) async -> Bool {
    guard let u = r.handle else { return true }
    u.close(force: true)
    let closed = await waitUntil(5) { self.harness.closedIDs.contains(u.id) }
    var removed = true
    if let id = r.tabID {
      removed = await evalWait(control.handle, "events.some(e => e.ev === 'removed' && e.id === \(id))", equals: "true", timeout: 4) == "true"
    }
    await sleepSeconds(0.5)  // Chrome closes the now-empty Chrome window
    harness.selectTab(control)
    return closed && removed
  }

  func jsString(_ s: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [s])
    let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
    return String(arr.dropFirst().dropLast())
  }

  /// One of each creation path, each closed before the next (a second tab into a still-open Chrome-created window
  /// is chrometabs-multi's). Then links and popups inside a Chrome-created tab.
  func suiteChromeTabs() async {
    guard let (_, control) = await openTabsProbeControl() else {
      check("tabs-probe-control", false, "tabs-probe extension / control page not available")
      return
    }
    // Baseline: link hover and media capture in a Dew tab.
    let native = harness.newTab(url: fixture("popups.html"))
    _ = await waitLoaded(native.handle)
    let nativeHover = await hoverLinkCheck(native.handle, selector: "#plain")
    check("dew-tab-link-hover", nativeHover.ok, nativeHover.detail)
    // The startup-cache getUserMedia race is gumloop's gum-startup-race; here the media checks test the capture paths.
    notes.append("chrometabs media settle: " + (await settleMediaPermissionCache(native.handle)))
    let nativeMedia = await mediaCaptureCheck(native.handle, answerAfter: 2)
    check("dew-tab-getusermedia-2s", nativeMedia.ok, nativeMedia.detail)
    native.handle.close(force: true)
    harness.selectTab(control)
    let page = fixture("basic2.html").absoluteString
    let cases: [(String, String, String)] = [
      ("tabs-create-active", "chrome.tabs.create({url: \(jsString(page + "?c=active")), active: true}).then(t => t.id)", "?c=active"),
      ("tabs-create-background", "chrome.tabs.create({url: \(jsString(page + "?c=bg")), active: false}).then(t => t.id)", "?c=bg"),
      ("tabs-create-windowId", "chrome.windows.getCurrent().then(w => chrome.tabs.create({url: \(jsString(page + "?c=win")), windowId: w.id})).then(t => t.id)", "?c=win"),
      ("windows-create-normal", "chrome.windows.create({url: \(jsString(page + "?c=wnormal")), type: 'normal'}).then(w => w.tabs[0].id)", "?c=wnormal"),
      ("windows-create-popup", "chrome.windows.create({url: \(jsString(page + "?c=wpopup")), type: 'popup', width: 520, height: 420}).then(w => w.tabs[0].id)", "?c=wpopup"),
      ("open-options-page", "chrome.runtime.openOptionsPage().then(() => null)", "options.html"),
    ]
    for (name, js, expect) in cases {
      let r = await chromeTab(name, control: control, expect: expect) { await self.eval(control.handle, js, gesture: true) }
      // Only a popup window reaches the app as one (`TabRuntime.unparented`: a card over the page in focus).
      let disposition = harness.lastUnparentedDisposition
      check("chrometab-\(name)-disposition", disposition == (name == "windows-create-popup" ? .newPopup : .newForegroundTab), "\(String(describing: disposition))")
      let closed = await closeChromeTab(r, control: control)
      check("chrometab-\(name)", r.ok && closed, (r.ok ? "adopted as a Dew tab, no Chrome window; " : "") + r.detail.joined(separator: " | ") + " closed=\(closed)")
    }
    // DevTools protocol Target.createTarget (page session of the control tab).
    let cdpURL = page + "?c=cdp"
    let rc = await chromeTab("cdp-create-target", control: control, expect: "?c=cdp") {
      let (res, err) = await DewEngineBootstrap.devTools(control.handle, method: "Target.createTarget", params: "{\"url\":\(self.jsString(cdpURL))}")
      if res == nil { self.notes.append("Target.createTarget: \(err ?? "?")") }
      return nil
    }
    let rcClosed = await closeChromeTab(rc, control: control)
    check("chrometab-cdp-create-target", rc.ok && rcClosed, rc.detail.joined(separator: " | ") + " closed=\(rcClosed)")

    // A bubble Chrome anchors in the (hidden) toolbar of a Chrome-created tab's window never shows over Dew (0.0.41:
    // "uBlock Origin Lite is disabled — accept the new permissions" under Chrome's toolbar in the page). Chrome's
    // zoom bubble, which it shows in the location bar when an extension zooms the tab (chrome.tabs.setZoom), is one
    // (chrome.action.openPopup isn't: Chrome refuses it for a window that isn't key, and a ghost never is).
    let br = await chromeTab("toolbar-bubble", control: control, expect: "?c=bubble") {
      await self.eval(control.handle, "chrome.tabs.create({url: \(self.jsString(page + "?c=bubble"))}).then(t => t.id)", gesture: true)
    }
    if let bu = br.handle, let id = br.tabID {
      harness.selectTab(harness.tab(for: bu) ?? control)
      await sleepSeconds(0.3)
      // Extension APIs on a Chrome-created tab's window (a normal window without Chrome's UI is still one to them).
      let apis = await extensionWindowAPIsCheck(bu, tabID: id, control: control, expectType: "normal")
      check("chrometab-extension-apis", apis.ok, apis.detail)
      let bubbleSampler = ForeignWindowSampler(exclude: [harness.window])
      bubbleSampler.start()
      let childrenBefore = chromeWidgetChildCount()
      let res = await eval(control.handle, "zoomTab(\(id), 1.5)", gesture: true)
      let noTopUI = noChromeTopUIPatchApplied
      let shown = await waitUntil(noTopUI ? 1.5 : 3) { self.chromeWidgetChildCount() > childrenBefore }
      await sleepSeconds(1.0)
      bubbleSampler.stop()
      let keyOK = harness.window.isKeyWindow || !NSApp.isActive
      // Hidden as a bubble of the hidden toolbar (placed there), not only by the rule that keeps click-through
      // Chromium child windows invisible. With patch 0019 the window has no location bar and Chrome shows no zoom
      // bubble at all.
      let hiddenAsBubble = (DewEngineBootstrap.diagnostics(bu)["chromeUIWindows.bubble"] as? Int ?? 0) >= 1
      let bubbleOK = noTopUI ? !shown : shown && hiddenAsBubble
      check("chrometab-toolbar-bubble-hidden", res == "\"1.5\"" && bubbleOK && bubbleSampler.problems.isEmpty && keyOK,
            "setZoom=\(res ?? "nil") \(noTopUI ? "no top UI (0019): " : "")bubble=\(shown) \(chromeUIWindowCounts(bu)) hostKey=\(harness.window.isKeyWindow) samples=\(bubbleSampler.samples) chromeWindow=\(bubbleSampler.problems.prefix(4))")
      _ = await eval(control.handle, "zoomTab(\(id), 1)", gesture: true)

      // Chrome's UI changing after adoption stays out of the page: the insets follow Chromium's layout. HTML full screen
      // in a Chrome-created tab: Chrome hides its toolbar there and shows it again on the way out, so the top inset goes
      // down and back up.
      let d0 = DewEngineBootstrap.diagnostics(bu)
      let entered = await eval(bu, "document.documentElement.requestFullscreen().then(() => 'ok', e => 'ERR ' + e.message)", gesture: true)
      await sleepSeconds(1.0)
      let inFullscreen = await chromeUIHiddenCheck(bu)
      let topIn = DewEngineBootstrap.diagnostics(bu)["foreignInsetTop"] as? Double ?? -1
      let exited = await eval(bu, "(document.fullscreenElement ? document.exitFullscreen() : Promise.resolve()).then(() => 'ok', e => 'ERR ' + e.message)", gesture: true)
      await sleepSeconds(1.0)
      let outOfFullscreen = await chromeUIHiddenCheck(bu)
      let topBefore = d0["foreignInsetTop"] as? Double ?? -1
      let topOut = DewEngineBootstrap.diagnostics(bu)["foreignInsetTop"] as? Double ?? -1
      // With patch 0019 there is no UI to hide or show again: the top inset stays 0.
      let insetsMoved = noTopUI ? topBefore == 0 && topIn == 0 && topOut == 0 : topIn < topBefore - 20 && abs(topOut - topBefore) < 2
      check("chrometab-chrome-ui-fullscreen", inFullscreen.ok && outOfFullscreen.ok && insetsMoved,
            "enter=\(entered ?? "nil") exit=\(exited ?? "nil") inset top \(topBefore) → \(topIn) → \(topOut); in: \(inFullscreen.detail); out: \(outOfFullscreen.detail)")

      // Rapid changes: full screen in and out 10 times, each step waited for (a toggle while the previous one is still on
      // its way is the separate full-screen toggle race). Before the last exit the engine's limit is lowered to 1 change
      // a second, so the last layout lands past it: the insets must still settle on it (the engine looks again once the
      // second is over).
      func race(_ js: String) -> String { "Promise.race([\(js).then(() => 'ok', e => 'ERR ' + e.message), new Promise(r => setTimeout(() => r('timeout'), 1500))])" }
      var toggleResults: [String] = []
      let limitedBefore = DewEngineBootstrap.diagnostics(bu)["foreignLayoutRateLimited"] as? Int ?? 0
      for i in 0..<10 {  // each request needs its own user activation
        toggleResults.append(await eval(bu, race("document.documentElement.requestFullscreen()"), gesture: true) ?? "nil")
        _ = await evalWait(bu, "!!document.fullscreenElement", equals: "true", timeout: 2)
        if i == 9 { DewEngineBootstrap.setForeignLayoutBurstLimitForTesting(1) }
        toggleResults.append(await eval(bu, race("(document.fullscreenElement ? document.exitFullscreen() : Promise.resolve())"), gesture: true) ?? "nil")
        _ = await evalWait(bu, "!document.fullscreenElement", equals: "true", timeout: 2)
      }
      await sleepSeconds(1.5)
      DewEngineBootstrap.setForeignLayoutBurstLimitForTesting(10)
      let toggles = toggleResults.filter { $0 == "\"ok\"" }.count
      let afterToggles = await chromeUIHiddenCheck(bu)
      let dT = DewEngineBootstrap.diagnostics(bu)
      let topAfterToggles = dT["foreignInsetTop"] as? Double ?? -1
      let limited = (dT["foreignLayoutRateLimited"] as? Int ?? 0) - limitedBefore
      check("chrometab-chrome-ui-settles", afterToggles.ok && abs(topAfterToggles - topBefore) < 2 && (noTopUI || limited >= 1),
            "steps ok \(toggles)/20 (others: \(Set(toggleResults.filter { $0 != "\"ok\"" }))) inset top \(topBefore) → \(topAfterToggles), updates \(dT["foreignInsetUpdates"] ?? "?"), seconds past the limit \(limited); \(afterToggles.detail)")

      // No Chromium passkey UI in a Chrome-created tab either: passkey autofill unavailable, a security key sign-in
      // rejected at once, no dialog (on localhost: an IP address is no relying party).
      let passkeyPage = altFixtures.appendingPathComponent("passkey.html").absoluteString + "?c=chrometab"
      _ = await eval(bu, "location.href = \(jsString(passkeyPage)); 'ok'")
      _ = await waitUntil(8) { (bu.state.url?.absoluteString ?? "").contains("c=chrometab") && !bu.state.isLoading }
      await sleepSeconds(0.3)
      let passkeyChildrenBefore = Set(chromeWidgetChildren().map { ObjectIdentifier($0) })
      let cma = await evalValue(bu, "PublicKeyCredential.isConditionalMediationAvailable()") as? Bool
      _ = await eval(bu, "setTimeout(() => modalGet('usb'), 0); 'ok'", gesture: true)
      let passkeyGet = await evalWait(bu, "window.__passkey['get-usb'] || 'none'", equals: "\"rejected:NotAllowedError\"", timeout: 2) ?? "nil"
      await sleepSeconds(1.5)
      let passkeyDialogs = chromeWidgetChildren().filter { !passkeyChildrenBefore.contains(ObjectIdentifier($0)) }
      if !chromiumPasskeyFlows.isEmpty {
        envBlocked("chrometab-no-passkey-ui", "control (DEW_ENGINE_CHROMIUM_PASSKEYS=\(chromiumPasskeyFlows)): cma=\(cma.map(String.init) ?? "nil") get=\(passkeyGet) dialogs \(passkeyDialogs.map { "\($0.className) \(NSStringFromRect($0.frame))" })")
        // Chromium's dialog is up with the request pending: a new document ends both, so the print preview below
        // isn't kept behind it.
        _ = await eval(bu, "location.href = \(jsString(passkeyPage + "-again")); 'ok'")
        _ = await waitUntil(8) { (bu.state.url?.absoluteString ?? "").contains("chrometab-again") && !bu.state.isLoading }
        _ = await waitUntil(3) { passkeyDialogs.allSatisfy { !$0.isVisible } }
      } else {
        check("chrometab-no-passkey-ui", cma == false && passkeyGet == "\"rejected:NotAllowedError\"" && passkeyDialogs.isEmpty,
              "isConditionalMediationAvailable=\(cma.map(String.init) ?? "nil") security key get: \(passkeyGet); new Chromium child windows: \(passkeyDialogs.map { "\($0.className) \(NSStringFromRect($0.frame))" }) \(chromeUIWindowCounts(bu))")
      }

      // A tab-modal dialog of a Chrome-created tab is the page's: it reaches into the hidden toolbar (Chrome puts its top
      // 3 px above the toolbar's bottom) but stays visible, clickable and able to take the keyboard. Chrome's print
      // preview (an allowed exception). Last: the page waits on the preview until the tab closes.
      let dialogsBefore = Set(chromeWidgetChildren().map { ObjectIdentifier($0) })
      _ = await eval(bu, "setTimeout(() => print(), 0); 'ok'", gesture: true)
      var dialog: NSWindow?
      // Chromium patch 0029: the app shows the passkey dialog as its own (this harness's page cancels it), so Chromium
      // opens no window for it and the page's call fails at once.
      let appShowsPasskeys = DewEngineBootstrap.diagnostics(bu)["passkeyDialog"] as? Bool == true
      _ = await waitUntil(appShowsPasskeys ? 3 : 8) {
        dialog = self.chromeWidgetChildren().first { !dialogsBefore.contains(ObjectIdentifier($0)) && $0.frame.width > 200 && $0.frame.height > 100 }
        return dialog.map { $0.alphaValue > 0.5 } ?? false
      }
      await sleepSeconds(0.5)
      if appShowsPasskeys {
        let result = await eval(bu, "Promise.race([window.__webauthn || Promise.resolve('no call'), new Promise(r => setTimeout(() => r('pending'), 300))])")
        check("chrometab-tab-modal-dialog-shown", dialog == nil && result == "\"ERR NotAllowedError\"",
              "patch 0029: Chromium window \(dialog.map { "\($0.className) \(NSStringFromRect($0.frame))" } ?? "none"), call \(result ?? "nil")")
      } else if let dlg = dialog {
        check("chrometab-tab-modal-dialog-shown", dlg.alphaValue > 0.5 && !dlg.ignoresMouseEvents && dlg.canBecomeKey,
              "print preview \(dlg.className) \(NSStringFromRect(dlg.frame)) alpha=\(dlg.alphaValue) ignoresMouse=\(dlg.ignoresMouseEvents) canBecomeKey=\(dlg.canBecomeKey) \(chromeUIWindowCounts(bu))")
      } else {
        let others = NSApp.windows.filter { $0.isVisible && $0.className.contains("NativeWidget") && !DewEngineBootstrap.isGhostWindow($0) }
          .map { "\($0.className) \(NSStringFromRect($0.frame)) alpha=\($0.alphaValue) parent=\($0.parent.map { DewEngineBootstrap.isGhostWindow($0) ? "ghost" : $0.className } ?? "none")" }
        check("chrometab-tab-modal-dialog-shown", false, "no print preview: Chromium windows \(others) \(chromeUIWindowCounts(bu)) page=\(bu.state.url?.absoluteString ?? "nil") title=\(bu.state.title ?? "nil")")
      }
      _ = await closeChromeTab(br, control: control)
    } else {
      for name in ["chrometab-extension-apis", "chrometab-toolbar-bubble-hidden", "chrometab-chrome-ui-fullscreen", "chrometab-chrome-ui-settles", "chrometab-no-passkey-ui", "chrometab-tab-modal-dialog-shown"] {
        check(name, false, "no Chrome-created tab: " + br.detail.joined(separator: " | "))
      }
    }

    // Links and popups inside a Chrome-created tab behave like in a Dew tab.
    let lr = await chromeTab("links", control: control, expect: "popups.html") {
      await self.eval(control.handle, "chrome.tabs.create({url: \(self.jsString(self.fixture("popups.html").absoluteString))}).then(t => t.id)", gesture: true)
    }
    guard let u = lr.handle else {
      check("chrometab-links-tab", false, lr.detail.joined(separator: " | "))
      return
    }
    harness.selectTab(harness.tab(for: u) ?? control)
    // Link hover: no Chrome status bubble window; the app gets didHoverLink like for Dew tabs.
    let hover = await hoverLinkCheck(u, selector: "#plain")
    check("chrometab-link-hover", hover.ok, hover.detail)
    // Media capture (gUM AbortError in a Chrome-created tab): the request reaches the app like for Dew tabs
    // and the granted stream stays live — answered at once and after 2 s (a person answering the prompt).
    for delay in [0.0, 2.0] {
      let r = await mediaCaptureCheck(u, answerAfter: delay)
      check("chrometab-getusermedia-\(Int(delay))s", r.ok, r.detail)
    }
    let screen = await screenCaptureRequestCheck(u)
    check("chrometab-getdisplaymedia-request", screen.ok, screen.detail)
    // Sized cross-origin OAuth popup: popup modal via the app, keeps window.opener, posts back, closes itself.
    var sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    let before = harness.childOpens.count
    let opened = await eval(u, "openAuth()", gesture: true)
    let child = await waitUntil(6) { self.harness.childOpens.count > before }
    let rec = harness.childOpens.last
    let token = await evalWait(u, "oauthResult && (oauthResult.token + '|' + oauthResult.sourceIsPopup)", equals: "\"tok-42|true\"", timeout: 8)
    var popupClosed = false
    if let c = rec?.child { popupClosed = await waitUntil(6) { self.harness.closedIDs.contains(c.id) } }
    sampler.stop()
    check("chrometab-oauth-popup", opened == "true" && child && rec?.parent == u.id && rec?.disposition == .newPopup && rec?.features.width == 480
            && token == "\"tok-42|true\"" && popupClosed && sampler.problems.isEmpty,
          "open=\(opened ?? "nil") child=\(child) parent=\(rec.map { $0.parent == u.id } ?? false) disp=\(String(describing: rec?.disposition)) w=\(String(describing: rec?.features.width)) token=\(token ?? "nil") closed=\(popupClosed) chromeWindow=\(sampler.problems.prefix(3))")
    // target=_blank → sub-page (new foreground tab child), reparented, no Chrome window.
    sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    let before2 = harness.childOpens.count
    _ = await eval(u, "document.getElementById('blank').click(); true", gesture: true)
    let blank = await waitUntil(6) { self.harness.childOpens.count > before2 }
    let brec = harness.childOpens.last
    if let bc = brec?.child, blank { _ = await waitLoaded(bc) }
    let bReparented = await waitUntil(3) { brec.map { (DewEngineBootstrap.diagnostics($0.child)["reparented"] as? Bool) == true } ?? false }
    await sleepSeconds(0.3)
    sampler.stop()
    let bTopUI = brec.map { noChromeTopUI($0.child) } ?? (ok: true, detail: "")
    check("chrometab-target-blank", bTopUI.ok && blank && brec?.parent == u.id && brec?.disposition == .newForegroundTab && brec?.child.state.url?.lastPathComponent == "basic2.html"
            && bReparented && sampler.problems.isEmpty,
          "child=\(blank) disp=\(String(describing: brec?.disposition)) url=\(brec?.child.state.url?.absoluteString ?? "nil") reparented=\(bReparented) chromeWindow=\(sampler.problems.prefix(3))\(bTopUI.detail)")
    brec?.child.close(force: true)
    // Unsized window.open → new tab child.
    harness.selectTab(harness.tab(for: u) ?? control)
    sampler = ForeignWindowSampler(exclude: [harness.window])
    sampler.start()
    let before3 = harness.childOpens.count
    _ = await eval(u, "!!window.open(location.origin + '/basic.html?unsized')", gesture: true)
    let unsized = await waitUntil(6) { self.harness.childOpens.count > before3 }
    let urec = harness.childOpens.last
    if let uc = urec?.child, unsized { _ = await waitLoaded(uc) }
    let uReparented = await waitUntil(3) { urec.map { (DewEngineBootstrap.diagnostics($0.child)["reparented"] as? Bool) == true } ?? false }
    await sleepSeconds(0.3)
    sampler.stop()
    let uTopUI = urec.map { noChromeTopUI($0.child) } ?? (ok: true, detail: "")
    check("chrometab-window-open-unsized", uTopUI.ok && unsized && urec?.parent == u.id && (urec?.child.state.url?.absoluteString ?? "").contains("unsized") && uReparented && sampler.problems.isEmpty,
          "child=\(unsized) disp=\(String(describing: urec?.disposition)) url=\(urec?.child.state.url?.absoluteString ?? "nil") reparented=\(uReparented) chromeWindow=\(sampler.problems.prefix(3))\(uTopUI.detail)")
    urec?.child.close(force: true)
    _ = await closeChromeTab(lr, control: control)
    control.handle.close(force: true)
  }

  /// Several Chrome-created tabs alive at once (≥ 5 tabs.create, windows.create, CDP createTarget,
  /// two NTP "post-install" tabs back to back). Crashes the browser process with an unpatched CEF 154 (a second tab
  /// Chrome inserts into a Chrome window that already has one CHECK-fails in TabStripModel::IsTabSelected), so it
  /// runs as its own suite.
  func suiteChromeTabsMulti() async {
    guard let (_, control) = await openTabsProbeControl() else {
      check("tabs-probe-control", false, "tabs-probe extension / control page not available")
      return
    }
    let page = fixture("basic2.html").absoluteString
    var results: [String] = []
    var handles: [any BrowserHandle] = []
    var ok = true
    for i in 0..<6 {
      let variant = ["active: true", "active: false", "active: true, windowId: w.id", "active: false, windowId: w.id", "active: true", "active: true"][i]
      let js = "chrome.windows.getCurrent().then(w => chrome.tabs.create({url: \(jsString(page + "?m=\(i)")), \(variant)})).then(t => t.id)"
      progress("chrometabs-multi: tabs.create #\(i) (\(variant))")
      let r = await chromeTab("multi-\(i)", control: control, expect: "?m=\(i)") { await self.eval(control.handle, js, gesture: true) }
      ok = ok && r.ok
      results.append("#\(i) \(r.ok ? "ok" : r.detail.joined(separator: " / "))")
      if let h = r.handle { handles.append(h) }
      harness.selectTab(control)
      await sleepSeconds(1)
    }
    check("chrometabs-multi-tabs-create-6-alive", ok && handles.count == 6, results.joined(separator: " | "))
    for (i, js) in ["chrome.windows.create({url: \(jsString(page + "?w=0"))}).then(w => w.tabs[0].id)",
                    "chrome.windows.create({url: \(jsString(page + "?w=1")), type: 'popup', width: 500, height: 400}).then(w => w.tabs[0].id)"].enumerated() {
      let r = await chromeTab("multi-window-\(i)", control: control, expect: "?w=\(i)") { await self.eval(control.handle, js, gesture: true) }
      check("chrometabs-multi-windows-create-\(i)", r.ok, r.detail.joined(separator: " | "))
      if let h = r.handle { handles.append(h) }
      harness.selectTab(control)
    }
    for i in 0..<2 {
      let url = page + "?cdp=\(i)"
      let r = await chromeTab("multi-cdp-\(i)", control: control, expect: "?cdp=\(i)") {
        _ = await DewEngineBootstrap.devTools(control.handle, method: "Target.createTarget", params: "{\"url\":\(self.jsString(url))}")
        return nil
      }
      check("chrometabs-multi-cdp-create-target-\(i)", r.ok, r.detail.joined(separator: " | "))
      if let h = r.handle { handles.append(h) }
      harness.selectTab(control)
    }
    // Two Web Store post-install New Tab pages back to back: the engine drops them silently.
    DewEngineBootstrap.suppressPostInstallTabs(engine, seconds: 5)
    let before = harness.unparented.count
    _ = await eval(control.handle, "Promise.all([chrome.tabs.create({}), chrome.tabs.create({})]).then(ts => ts.length)", gesture: true)
    await sleepSeconds(2.5)
    check("chrometabs-multi-two-post-install-tabs", harness.unparented.count == before, "delivered to the app: \(harness.unparented.count - before) (expected 0: both closed by the engine)")
    for h in handles { h.close(force: true) }
    control.handle.close(force: true)
  }
}

extension SelfTestRunner {
  /// Two RTCPeerConnections, data channel only (no media, no capture): "ping" when ICE connects over 127.0.0.1, else
  /// "timeout:<ice>/<connection>" after 6 s.
  static let dataChannelLoopbackJS = """
  (async () => {
    const a = new RTCPeerConnection(), b = new RTCPeerConnection();
    const pendingA = [], pendingB = [], errors = [];
    // Only 127.0.0.1 is signaled (IPv4 UDP host candidates, same port; none in the descriptions): checks to the Mac's
    // LAN address make macOS ask for Local Network access. Why this connects: Tests/Fixtures/media/rtc-loopback.js.
    function loopbackCandidate(c) {
      const f = c.candidate.split(' ');
      if (f.length < 8 || f[2].toLowerCase() !== 'udp' || f[7] !== 'host' || f[4].indexOf(':') >= 0) return null;
      f[4] = '127.0.0.1';
      return { candidate: f.join(' '), sdpMid: c.sdpMid, sdpMLineIndex: c.sdpMLineIndex, usernameFragment: c.usernameFragment };
    }
    function relay(peer, pending, candidate) {
      if (!candidate || !(candidate = loopbackCandidate(candidate))) return;
      if (!peer.remoteDescription) { pending.push(candidate); return; }
      peer.addIceCandidate(candidate).catch(e => errors.push(e.name));
    }
    const bare = d => ({ type: d.type, sdp: d.sdp.replace(/^a=(candidate|end-of-candidates).*\\r\\n/gm, '') });
    a.onicecandidate = e => relay(b, pendingB, e.candidate);
    b.onicecandidate = e => relay(a, pendingA, e.candidate);
    const got = new Promise(r => { b.ondatachannel = e => { e.channel.onmessage = m => r(m.data); }; });
    const ch = a.createDataChannel('probe');
    ch.onopen = () => ch.send('ping');
    await a.setLocalDescription(); await b.setRemoteDescription(bare(a.localDescription));
    for (const candidate of pendingB.splice(0)) await b.addIceCandidate(candidate);
    await b.setLocalDescription(); await a.setRemoteDescription(bare(b.localDescription));
    for (const candidate of pendingA.splice(0)) await a.addIceCandidate(candidate);
    const res = await Promise.race([got, new Promise(r => setTimeout(() => r('timeout:' + a.iceConnectionState + '/' + a.connectionState + ';iceErrors=' + errors.join(',')), 6000))]);
    a.close(); b.close();
    return res;
  })()
  """
}

// MARK: flicker — page open / tab switch / resize in a Dew-like host, sampled every run-loop turn

/// Samples a browser's view geometry on every main run-loop turn (observer, common modes): the page's
/// RenderWidgetHostViewCocoa must fill its WebContentsViewCocoa, which must fill the host view, once the ghost is on
/// screen. Also samples in-process window captures (~16 ms) for the fill.html color layout.
@MainActor final class PageFlickerSampler {
  let handle: any BrowserHandle
  let window: NSWindow
  let t0 = Date()
  let captureFor: TimeInterval
  let pagePoint: (CGFloat, CGFloat) -> NSPoint
  private var observer: CFRunLoopObserver?
  private var timer: Timer?
  private(set) var turns = 0
  private(set) var displayedMs: Double?
  private(set) var wrongBeforeDisplay = 0
  private(set) var wrongAfterDisplay: [String] = []
  private(set) var captures = 0
  private(set) var firstPaintMs: Double?
  private(set) var badCaptures: [String] = []
  init(handle: any BrowserHandle, window: NSWindow, captureFor: TimeInterval, pagePoint: @escaping (CGFloat, CGFloat) -> NSPoint) {
    self.handle = handle; self.window = window; self.captureFor = captureFor; self.pagePoint = pagePoint
  }
  var ms: Double { Date().timeIntervalSince(t0) * 1000 }

  func start() {
    let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue |
                                                 CFRunLoopActivity.beforeTimers.rawValue, true, 0) { _, _ in
      MainActor.assumeIsolated { self.sampleFrames() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    observer = o
    let t = Timer(timeInterval: 0.016, repeats: true) { _ in MainActor.assumeIsolated { self.sampleCapture() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
    timer?.invalidate()
    timer = nil
  }

  private func find(_ root: NSView, _ cls: String) -> NSView? {
    for v in root.subviews {
      if NSStringFromClass(type(of: v)) == cls { return v }
      if let f = find(v, cls) { return f }
    }
    return nil
  }

  private func sampleFrames() {
    turns += 1
    let host = handle.view
    if displayedMs == nil, (DewEngineBootstrap.diagnostics(handle)["ghostWindowVisible"] as? Bool) == true, host.window != nil {
      displayedMs = ms
    }
    guard let wcv = find(host, "WebContentsViewCocoa"), let rwhv = find(wcv, "RenderWidgetHostViewCocoa") else { return }
    let wrongRWHV = !NSEqualRects(rwhv.frame, wcv.bounds)
    let wrongWCV = abs(wcv.bounds.width - host.bounds.width) > 0.5 || abs(wcv.bounds.height - host.bounds.height) > 0.5
    guard wrongRWHV || wrongWCV else { return }
    if displayedMs == nil {
      wrongBeforeDisplay += 1
    } else if wrongAfterDisplay.count < 20 {
      wrongAfterDisplay.append(String(format: "+%.0f ms rwhv=%@ wcv=%@ host=%@", ms, NSStringFromRect(rwhv.frame), NSStringFromRect(wcv.frame),
                                      NSStringFromSize(host.bounds.size)))
    }
  }

  private func sampleCapture() {
    guard ms <= captureFor * 1000, let img = WindowCapture.capture(window) else { return }
    captures += 1
    let v = handle.view.bounds.size
    func px(_ x: CGFloat, _ y: CGFloat) -> NSColor? { WindowCapture.pixel(img, in: window, at: pagePoint(x, y)) }
    func rgb(_ c: NSColor?) -> String { guard let c else { return "nil" }; return String(format: "%.2f,%.2f,%.2f", c.redComponent, c.greenComponent, c.blueComponent) }
    let top = px(40, 30), mid = px(v.width / 2, v.height / 2), br = px(v.width - 40, v.height - 40), bl = px(40, v.height - 40)
    let blue = { (c: NSColor?) -> Bool in guard let c else { return false }; return c.blueComponent > c.redComponent + 0.3 && c.blueComponent > c.greenComponent + 0.2 }
    let green = { (c: NSColor?) -> Bool in guard let c else { return false }; return c.greenComponent > c.redComponent + 0.25 && c.greenComponent > c.blueComponent + 0.12 }
    let red = { (c: NSColor?) -> Bool in guard let c else { return false }; return c.redComponent > c.greenComponent + 0.35 && c.redComponent > c.blueComponent + 0.35 }
    let yellow = { (c: NSColor?) -> Bool in guard let c else { return false }; return c.redComponent > 0.55 && c.greenComponent > 0.45 && c.blueComponent < 0.35 }
    let painted = blue(top) && green(mid) && red(br) && yellow(bl)
    if painted {
      if firstPaintMs == nil { firstPaintMs = ms }
    } else if firstPaintMs != nil, badCaptures.count < 12 {
      badCaptures.append(String(format: "+%.0f ms top=%@ mid=%@ br=%@ bl=%@", ms, rgb(top), rgb(mid), rgb(br), rgb(bl)))
    }
  }
}

extension SelfTestRunner {
  /// No flicker as pages open. Dew-like hosting (`selfTestHostView`, 1500×1100
  /// window): N page opens (SELFTEST_FLICKER_N, default 5), a tab switch back to a hidden page and window resizes. Per
  /// page: geometry every run-loop turn from creation to +2 s, window captures every ~16 ms for 1.6 s (covers the
  /// engine's page-top color samples at +0.25 / +1.2 s after load), the viewport sizes the page saw, and the engine's
  /// content-fill corrections (must stay 0).
  func suiteFlicker() async {
    let n = Int(ProcessInfo.processInfo.environment["SELFTEST_FLICKER_N"] ?? "") ?? 5
    let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1500, height: 1100), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                     backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Self-test flicker host"
    var pages: [(handle: any BrowserHandle, hosting: NSView)] = []
    let probe = HarnessProbeDelegate()
    func observe(_ label: String, _ h: any BrowserHandle, seconds: Double, action: () async -> Void) async -> (ok: Bool, detail: String) {
      let before = (DewEngineBootstrap.diagnostics(h)["fillCorrections"] as? Int) ?? 0
      let s = PageFlickerSampler(handle: h, window: w, captureFor: min(seconds, 1.6)) { x, y in self.windowPoint(h, x: x, y: y) }
      s.start()
      await action()
      let end = Date().addingTimeInterval(seconds)
      while Date() < end { await sleepSeconds(0.05) }
      s.stop()
      let corrections = ((DewEngineBootstrap.diagnostics(h)["fillCorrections"] as? Int) ?? 0) - before
      let v = h.view.bounds.size
      let sizes = await eval(h, "JSON.stringify(window.sizes || [])") ?? "nil"
      let ok = s.displayedMs != nil && s.wrongAfterDisplay.isEmpty && s.firstPaintMs != nil && s.badCaptures.isEmpty && corrections == 0
      let detail = "displayed +\(Int(s.displayedMs ?? -1)) ms, first painted capture +\(Int(s.firstPaintMs ?? -1)) ms; \(s.turns) run-loop turns: "
        + "\(s.wrongAfterDisplay.count) wrong after display (\(s.wrongBeforeDisplay) before); \(s.captures) captures: \(s.badCaptures.count) bad after first paint; "
        + "corrections \(corrections); page sizes \(sizes.prefix(160)) view \(Int(v.width))x\(Int(v.height))"
        + (s.wrongAfterDisplay.isEmpty ? "" : " | frames: " + s.wrongAfterDisplay.prefix(3).joined(separator: "; "))
        + (s.badCaptures.isEmpty ? "" : " | captures: " + s.badCaptures.prefix(3).joined(separator: "; "))
      progress("flicker \(label): \(detail)")
      return (ok, detail)
    }
    // Page opens.
    for i in 0..<n {
      let h = engine.createBrowser(BrowserConfig(initialURL: nil, profile: .shared))
      h.delegate = probe
      let hosting = selfTestHostView(h.view)
      let r = await observe("open-\(i)", h, seconds: 2.0) {
        if let last = pages.last { last.handle.setVisible(false) }
        w.contentView = hosting
        if i == 0 { w.makeKeyAndOrderFront(nil) }
        h.setVisible(true)
        h.activate()
        h.load(fixture("fill.html?p=\(i)"))
      }
      check("flicker-page-open-\(i)", r.ok, r.detail)
      pages.append((h, hosting))
    }
    // Tab switch back to the first (hidden) page.
    if pages.count >= 2, let first = pages.first, let last = pages.last {
      let r = await observe("tab-switch", first.handle, seconds: 1.6) {
        last.handle.setVisible(false)
        w.contentView = first.hosting
        first.handle.setVisible(true)
        first.handle.activate()
      }
      check("flicker-tab-switch", r.ok, r.detail)
      // Window resizes (programmatic, 3 sizes 0.4 s apart): geometry must never be wrong for more than a turn, and
      // the page ends at the host's size.
      let h = first.handle
      let before = (DewEngineBootstrap.diagnostics(h)["fillCorrections"] as? Int) ?? 0
      let s = PageFlickerSampler(handle: h, window: w, captureFor: 0) { x, y in self.windowPoint(h, x: x, y: y) }
      s.start()
      var steps: [String] = []
      for size in [NSSize(width: 1200, height: 900), NSSize(width: 1600, height: 1000), NSSize(width: 1500, height: 1100)] {
        w.setContentSize(size)
        // The host view may be laid out in a later pass: wait for it to take the new size first.
        _ = await waitUntil(2) { abs(h.view.bounds.width - size.width) < 1 && abs(h.view.bounds.height - (w.contentView?.bounds.height ?? 0)) < 3 }
        let v = h.view.bounds.size
        let want = "\(Int(v.width))x\(Int(v.height))"
        let reached = await evalWait(h, "innerWidth + 'x' + innerHeight", equals: "\"\(want)\"", timeout: 3)
        steps.append("\(want)→page \(reached ?? "nil")")
        await sleepSeconds(0.4)
      }
      s.stop()
      let corrections = ((DewEngineBootstrap.diagnostics(h)["fillCorrections"] as? Int) ?? 0) - before
      let finalOK = steps.allSatisfy { step in
        let parts = step.components(separatedBy: "→page ")
        return parts.count == 2 && parts[1] == "\"\(parts[0])\""
      }
      check("flicker-window-resize", finalOK && s.wrongAfterDisplay.count <= 3 && corrections == 0,
            "\(steps.joined(separator: ", ")); \(s.turns) turns, \(s.wrongAfterDisplay.count) wrong (≤ 3 allowed: the resize turn itself); corrections \(corrections)"
            + (s.wrongAfterDisplay.isEmpty ? "" : " | " + s.wrongAfterDisplay.prefix(3).joined(separator: "; ")))
    }
    for p in pages { p.handle.close(force: true) }
    w.orderOut(nil)
    w.close()
    _ = probe
    harness.window.makeKeyAndOrderFront(nil)
  }
}

// MARK: restore-write / restore-verify — Chromium must never restore or open startup tabs (Dew owns sessions)

extension SelfTestRunner {
  /// Phase 1 of run-restore-test.sh: several tabs (incl. the internal extension management page), then waits to be
  /// killed (SIGTERM / SIGKILL) by the script.
  func suiteRestoreWrite() async {
    let ext = engine.extensions
    var probeID: String?
    do { probeID = try await ext.loadUnpacked(at: probeExtensionURL) } catch { notes.append("loadUnpacked: \(error)") }
    var tabs: [HarnessTab] = []
    for i in 0..<3 {
      let t = harness.newTab(url: fixture("basic.html?restore=\(i)"))
      _ = await waitLoaded(t.handle)
      tabs.append(t)
    }
    await sleepSeconds(2)  // let Chromium write whatever it writes
    let d = DewEngineBootstrap.diagnostics(engine)
    check("restore-write-session-open", tabs.count == 3 && probeID != nil,
          "tabs=\(tabs.map { $0.handle.state.url?.query ?? "?" }) probe=\(probeID ?? "nil") liveCefBrowsers=\(d["liveCefBrowsers"] ?? "?")")
    try? "ready".write(to: output.appendingPathComponent("restore-write-ready"), atomically: true, encoding: .utf8)
    // Written early so the killed run still leaves a report.
    try? JSONSerialization.data(withJSONObject: ["checks": checks.map { ["name": $0.name, "status": $0.status, "detail": $0.detail] }])
      .write(to: output.appendingPathComponent("engine-selftest-restore-write-partial.json"))
    await sleepSeconds(120)
  }

  /// "Allow this time" across a crash (`Tests/Fixtures/engine/run-allowonce-relaunch.sh`), phase 1: the camera and
  /// location allowed once on one site, the camera kept ("Remember for this site") on another as the control. Once Chrome
  /// has written its preferences (it does within 10 s of a change), they hold the kept one and never the one-time ones;
  /// then the script kills the app (SIGKILL) and `allowonce-verify` relaunches on the same profile.
  func suiteAllowOnceWrite() async {
    let kept = harness.newTab(url: altFixture("permissions.html"))
    _ = await waitLoaded(kept.handle)
    harness.mediaHandler = { r in r.respond(allowed: r.kinds, remember: true) }
    let keptResult = await eval(kept.handle, "cam(true, false)", gesture: true)
    _ = await eval(kept.handle, "stopCam()")
    let t = harness.newTab(url: fixture("permissions.html"))
    _ = await waitLoaded(t.handle)
    var offered: [Bool] = []
    harness.mediaHandler = { r in offered.append(r.canAllowOnce); r.respond(allowed: r.kinds, remember: false) }
    let onceResult = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    harness.permissionHandler = { r in offered.append(r.canAllowOnce); r.respond(.allow, remember: false) }
    _ = await eval(t.handle, "geo()")
    let media = await eval(t.handle, Self.mediaPermissionStateJS)
    // Chrome's setting, not navigator.permissions: that says "prompt" while macOS keeps Location from the app.
    let geo = mediaSite(t.handle).map { engine.contentSetting(.geolocation, origin: $0, profile: t.handle.profile) }
    harness.mediaHandler = nil
    harness.permissionHandler = nil
    guard let onceSite = mediaSite(t.handle), let keptSite = mediaSite(kept.handle) else {
      return check("allow-once-write", false, "no sites: \(String(describing: t.handle.state.url)) \(String(describing: kept.handle.state.url))")
    }
    guard offered == [true, true] else {
      return envBlocked("allow-once-write", "engine without Chromium patch 0033 (canAllowOnce \(offered))")
    }
    check("allow-once-write", keptResult == "\"ok:video\"" && onceResult == "\"ok:video\""
          && (media ?? "").hasPrefix("\"granted,") && geo == .allow,
          "kept \(keptSite): \(keptResult ?? "nil"); once \(onceSite): \(onceResult ?? "nil"), \(media ?? "nil"), location \(String(describing: geo))")
    let sites = ["once": onceSite.absoluteString, "kept": keptSite.absoluteString]
    try? JSONSerialization.data(withJSONObject: sites).write(to: allowOnceSitesFile)
    await sleepSeconds(14)
    // Chrome's preferences on disk: camera / location exceptions with an Allow (1), by host and port.
    let root = harness.options.dataDirectory.appendingPathComponent("Chromium", isDirectory: true)
    var allowed: [String: Set<String>] = [:]
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
      .filter { $0.lastPathComponent == "Preferences" } ?? []
    for file in files {
      guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let exceptions = ((json["profile"] as? [String: Any])?["content_settings"] as? [String: Any])?["exceptions"] as? [String: Any]
      else { continue }
      for type in ["media_stream_camera", "media_stream_mic", "geolocation", "geolocation_with_options"] {
        for (pattern, value) in exceptions[type] as? [String: Any] ?? [:] where (value as? [String: Any])?["setting"] as? Int == 1 {
          allowed[type, default: []].insert(pattern)
        }
      }
    }
    func hostPort(_ url: URL) -> String { "\(url.host() ?? "?"):\(url.port ?? 0)" }
    let keptOnDisk = allowed["media_stream_camera", default: []].contains { $0.contains(hostPort(keptSite)) }
    let onceOnDisk = allowed.values.flatMap { $0 }.filter { $0.contains(hostPort(onceSite)) }
    check("allow-once-not-in-preferences", keptOnDisk && onceOnDisk.isEmpty,
          "\(files.count) Preferences files; kept \(hostPort(keptSite)) on disk: \(keptOnDisk); one-time on disk: \(onceOnDisk)")
    try? "ready".write(to: output.appendingPathComponent("allowonce-write-ready"), atomically: true, encoding: .utf8)
    // Written early so the killed run still leaves a report.
    try? JSONSerialization.data(withJSONObject: ["checks": checks.map { ["name": $0.name, "status": $0.status, "detail": $0.detail] }])
      .write(to: output.appendingPathComponent("engine-selftest-allowonce-write-partial.json"))
    await sleepSeconds(120)
  }

  /// Phase 2 of `allowonce-write`, on the same profile after the kill: the one-time camera and location are gone, the
  /// kept camera is still allowed.
  func suiteAllowOnceVerify() async {
    let t = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(t.handle)
    guard let data = try? Data(contentsOf: allowOnceSitesFile),
          let sites = try? JSONSerialization.jsonObject(with: data) as? [String: String],
          let once = sites["once"].flatMap(URL.init(string:)), let kept = sites["kept"].flatMap(URL.init(string:)) else {
      return check("allow-once-gone-after-relaunch", false, "phase 1 left no sites (\(allowOnceSitesFile.path))")
    }
    let profile = t.handle.profile
    let camera = engine.contentSetting(.camera, origin: once, profile: profile)
    let location = engine.contentSetting(.geolocation, origin: once, profile: profile)
    let keptCamera = engine.contentSetting(.camera, origin: kept, profile: profile)
    check("allow-once-gone-after-relaunch", camera != .allow && location != .allow && keptCamera == .allow,
          "one-time \(once): camera \(camera), location \(location); kept \(kept): camera \(keptCamera)")
  }

  var allowOnceSitesFile: URL { harness.options.dataDirectory.appendingPathComponent("allowonce-sites.json") }

  /// Phase 2: relaunch on the same profile. Chromium must not create any browser by itself — neither at startup nor
  /// when the first page opens (that is when Chrome's SessionService would restore its last session).
  func suiteRestoreVerify() async {
    await sleepSeconds(4)
    let startup = harness.unparented.map { $0.state.url?.absoluteString ?? "nil" }
    let t = harness.newTab(url: fixture("basic.html?after-restore"))
    let loaded = await waitLoaded(t.handle)
    await sleepSeconds(4)
    let all = harness.unparented.map { $0.state.url?.absoluteString ?? "nil" }
    let d = DewEngineBootstrap.diagnostics(engine)
    check("restore-no-chrome-created-browsers", all.isEmpty,
          "Chrome-created browsers: \(all.count) (\(startup.count) before the first page) \(all.prefix(6)); liveCefBrowsers=\(d["liveCefBrowsers"] ?? "?")")
    let internalAsTab = harness.tabs.contains { ($0.handle.state.url?.absoluteString ?? "").hasPrefix("chrome://extensions") }
    check("restore-no-internal-page-as-tab", !internalAsTab, "tabs=\(harness.tabs.map { $0.handle.state.url?.absoluteString ?? "nil" })")
    check("restore-relaunch-loads", loaded, "loaded=\(loaded) url=\(t.handle.state.url?.absoluteString ?? "nil")")
    // Chromium deletes chromium.log when it starts: the killed run's is kept beside this run's.
    let chromium = harness.options.dataDirectory.appendingPathComponent("Chromium", isDirectory: true)
    let kept = ["chromium.previous.log", "chromium.log"].filter { FileManager.default.fileExists(atPath: chromium.appendingPathComponent($0).path) }
    check("restore-previous-chromium-log-kept", kept.count == 2, "present: \(kept)")
    let log = (try? String(contentsOf: harness.options.dataDirectory.appendingPathComponent("Chromium/dew-engine.log"), encoding: .utf8)) ?? ""
    notes.append("session data: " + (log.components(separatedBy: "\n").filter { $0.contains("dropped Chromium's own session data") }.last ?? "none dropped at this launch"))
  }
}

extension SelfTestRunner {
  /// "<camera>,<microphone>,<cameras with an id>,<microphones with an id>" as the page sees them (navigator.permissions,
  /// enumerateDevices): "granted,granted,1,1" once allowed, "prompt,prompt,0,0" before.
  static let geolocationStateJS = "navigator.permissions.query({name: 'geolocation'}).then(p => p.state)"

  /// "Remember for this site" off: an Allow is Chrome's "Allow this time" (Chromium patch 0033), kept in memory only. The
  /// page reads it as allowed while the visit lasts (permissions, device ids, the next request without a prompt), a site
  /// row's "Ask me first" doesn't end it, and it ends when the visit does (the tab goes to another site) or with a
  /// Website settings edit, never coming back. Camera and location; an engine without the patch reports ENV.
  func checkAllowOnce(_ t: HarnessTab) async {
    let home = t.handle.state.url ?? fixture("permissions.html")
    func arrive(_ h: any BrowserHandle, _ url: URL) async {
      h.load(url)
      _ = await evalWait(h, "location.host + ':' + (typeof cam)",
                         equals: "\"\(url.host() ?? ""):\(url.port ?? 0):function\"", timeout: 8)
    }
    func leaveAndReturn(_ h: (any BrowserHandle)? = nil) async {
      for url in [altFixture("permissions.html"), home] { await arrive(h ?? t.handle, url) }
    }
    func fields(_ state: String?) -> [String] { (state ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")).components(separatedBy: ",") }
    guard let site = mediaSite(t.handle) else { return check("allow-once-site", false, "no site for \(home)") }
    forgetMediaPermission(t.handle)
    var asked: [String] = []
    var offered: [Bool] = []
    harness.mediaHandler = { r in
      asked.append(r.kinds.map { "\($0)" }.sorted().joined(separator: "+"))
      offered.append(r.canAllowOnce)
      r.respond(allowed: r.kinds, remember: false)
    }
    let first = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    guard offered.first == true else {
      harness.mediaHandler = nil
      return envBlocked("getusermedia-allow-once", "engine without Chromium patch 0033: an Allow is kept (\"Always allow\"); offered=\(offered)")
    }
    let during = await eval(t.handle, Self.mediaPermissionStateJS)
    let again = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    // The site's own row says "Ask me first": not an edit, so the newer one-time Allow stands (asked once only).
    engine.reconcileContentSetting(.camera, origin: site, value: .ask, profile: t.handle.profile)
    let afterRow = await eval(t.handle, Self.mediaPermissionStateJS)
    let d = fields(during)
    check("getusermedia-allow-once", first == "\"ok:video\"" && again == "\"ok:video\"" && asked == ["camera"]
          && d.count == 4 && d[0] == "granted" && d[2] != "0" && fields(afterRow).first == "granted",
          "first=\(first ?? "nil") again=\(again ?? "nil") prompts=\(asked) during=\(during ?? "nil") after row Ask=\(afterRow ?? "nil")")
    // The visit ends (the tab goes to another site and back): asked again, as a new visit.
    await leaveAndReturn()
    let after = await eval(t.handle, Self.mediaPermissionStateJS)
    asked = []
    harness.mediaHandler = { r in asked.append(r.kinds.map { "\($0)" }.sorted().joined(separator: "+")); r.respond(allowed: [], remember: false) }
    let next = await eval(t.handle, "cam(true, false)", gesture: true)
    check("getusermedia-allow-once-ends-with-visit", fields(after).first == "prompt" && next == "\"err:NotAllowedError\"" && asked == ["camera"],
          "after leaving: \(after ?? "nil"); next request \(next ?? "nil") prompts=\(asked)")
    // A Website settings edit made while it lasts wins, and the one-time Allow doesn't come back when the edit is undone.
    harness.mediaHandler = { r in r.respond(allowed: r.kinds, remember: false) }
    _ = await eval(t.handle, "cam(true, false)", gesture: true)
    _ = await eval(t.handle, "stopCam()")
    let granted = await eval(t.handle, Self.mediaPermissionStateJS)
    engine.setContentSetting(.camera, origin: site, value: .block, profile: t.handle.profile)
    let never = await eval(t.handle, Self.mediaPermissionStateJS)
    engine.setContentSetting(.camera, origin: site, value: .default, profile: t.handle.profile)
    let reset = await eval(t.handle, Self.mediaPermissionStateJS)
    check("getusermedia-allow-once-loses-to-edit", fields(granted).first == "granted" && fields(never).first == "denied"
          && fields(reset).first == "prompt", "once \(granted ?? "nil") → Never \(never ?? "nil") → Ask \(reset ?? "nil")")
    harness.mediaHandler = nil

    // Location: the prompt's Allow without "Remember" (Chrome's AcceptThisTime through the CEF prompt).
    engine.setContentSetting(.geolocation, origin: site, value: .default, profile: t.handle.profile)
    var geoOffered: [Bool] = []
    harness.permissionHandler = { r in
      if r.kinds.contains(.geolocation) { geoOffered.append(r.canAllowOnce) }
      r.respond(.allow, remember: false)
    }
    // What the page gets depends on the Mac: with macOS Location undecided for the app, navigator.permissions says
    // "prompt" for an allowed site and geo() finds no position (err:3); with it off, "denied" and err:1
    // (GeolocationPermissionContextSystem). So Chrome's own setting for the site, one-time grants included, is checked.
    let geo = await eval(t.handle, "geo()")
    let geoDuring = engine.contentSetting(.geolocation, origin: site, profile: t.handle.profile)
    let geoPage = await eval(t.handle, Self.geolocationStateJS)
    await leaveAndReturn()
    let geoAfter = engine.contentSetting(.geolocation, origin: site, profile: t.handle.profile)
    check("geolocation-allow-once", geoOffered == [true] && geoDuring == .allow && geoAfter != .allow,
          "offered=\(geoOffered) geo()=\(geo ?? "nil") during=\(geoDuring) (page: \(geoPage ?? "nil")) after leaving=\(geoAfter)")
    harness.permissionHandler = nil

    // A private page: its own off-the-record profile ends the one-time grant with the visit too, and the regular profile
    // never sees it.
    let p = harness.newTab(url: home, profile: .incognito(id: "selftest-allow-once"))
    _ = await evalWait(p.handle, "location.host + ':' + (typeof cam)",
                       equals: "\"\(home.host() ?? ""):\(home.port ?? 0):function\"", timeout: 8)
    var privateAsked = 0
    var privateOffered: [Bool] = []
    harness.mediaHandler = { r in privateAsked += 1; privateOffered.append(r.canAllowOnce); r.respond(allowed: r.kinds, remember: false) }
    let privateFirst = await eval(p.handle, "cam(true, false)", gesture: true)
    _ = await eval(p.handle, "stopCam()")
    let privateDuring = await eval(p.handle, Self.mediaPermissionStateJS)
    let privateSetting = engine.contentSetting(.camera, origin: site, profile: p.handle.profile)
    let privateOnce = engine.contentSettingIsAllowedOnce(.camera, origin: site, profile: p.handle.profile)
    let regular = engine.contentSetting(.camera, origin: site, profile: t.handle.profile)
    let regularPage = await eval(t.handle, Self.mediaPermissionStateJS)
    await leaveAndReturn(p.handle)
    let privateAfter = await eval(p.handle, Self.mediaPermissionStateJS)
    harness.mediaHandler = { r in privateAsked += 1; r.respond(allowed: [], remember: false) }
    let privateNext = await eval(p.handle, "cam(true, false)", gesture: true)
    check("getusermedia-allow-once-private", privateOffered == [true] && privateFirst == "\"ok:video\""
          && fields(privateDuring).first == "granted" && privateSetting == .allow && privateOnce
          && regular != .allow && fields(regularPage).first == "prompt"
          && fields(privateAfter).first == "prompt" && privateNext == "\"err:NotAllowedError\"" && privateAsked == 2,
          "private: \(privateFirst ?? "nil") \(privateDuring ?? "nil") setting=\(privateSetting) once=\(privateOnce); regular \(regular), "
            + "page \(regularPage ?? "nil"); private after leaving \(privateAfter ?? "nil"), next \(privateNext ?? "nil"), asked \(privateAsked)")
    harness.mediaHandler = nil
    harness.closeTab(p)
  }

  /// Location's Always allow while macOS hasn't decided Location for Dew: Chromium reads the site's Allow as "ask" until it
  /// has (GeolocationPermissionContextSystem), so the site would ask at every load, and Dew asks macOS then, as Chrome's
  /// address bar does. An Allow asks it, a Never allow doesn't. macOS's answer is the test's here, so nothing pops up; the
  /// reload after shows what this Mac's own answer does to the site (a note).
  func checkLocationAsksMacOS(_ t: HarnessTab) async {
    let home = fixture("permissions.html")
    t.handle.load(home)
    _ = await waitLoaded(t.handle)
    guard let site = mediaSite(t.handle) else { return check("geolocation-allow-asks-macos", false, "no site for \(home)") }
    let macOS = DewEngineBootstrap.siteLocationStatus
    DewEngineBootstrap.siteLocationStatusOverride = .notDetermined
    defer { DewEngineBootstrap.siteLocationStatusOverride = nil }
    let profile = t.handle.profile
    engine.setContentSetting(.geolocation, origin: site, value: .default, profile: profile)
    var prompts = 0
    var answer: (decision: PermissionDecision, remember: Bool) = (.deny, true)
    harness.permissionHandler = { r in
      if r.kinds.contains(.geolocation) { prompts += 1 }
      r.respond(answer.decision, remember: answer.remember)
    }
    let start = DewEngineBootstrap.siteLocationAsked
    let refused = await eval(t.handle, "geo()")
    let askedAfterNever = DewEngineBootstrap.siteLocationAsked - start
    engine.setContentSetting(.geolocation, origin: site, value: .default, profile: profile)
    answer = (.allow, true)
    _ = await eval(t.handle, "geo()")
    let askedAfterAllow = DewEngineBootstrap.siteLocationAsked - start
    let kept = engine.contentSetting(.geolocation, origin: site, profile: profile)
    let promptsBefore = prompts
    t.handle.reload(ignoringCache: false)
    _ = await evalWait(t.handle, "typeof geo", equals: "\"function\"", timeout: 8)
    _ = await eval(t.handle, "geo()")
    notes.append("location: macOS's answer for this app \(macOS.rawValue) (0 undecided); the site asked again after a reload: "
                 + "\(prompts > promptsBefore)")
    harness.permissionHandler = nil
    engine.setContentSetting(.geolocation, origin: site, value: .default, profile: profile)
    check("geolocation-allow-asks-macos", refused == "\"err:1\"" && askedAfterNever == 0 && promptsBefore == 2
          && askedAfterAllow == 1 && kept == .allow,
          "Never allow: \(refused ?? "nil"), macOS asked \(askedAfterNever); Always allow: kept \(kept), macOS asked "
            + "\(askedAfterAllow); site prompts \(promptsBefore)")
  }

  static let mediaPermissionStateJS = """
    Promise.all([navigator.permissions.query({name: 'camera'}), navigator.permissions.query({name: 'microphone'}),
                 navigator.mediaDevices.enumerateDevices()])
      .then(([c, m, d]) => [c.state, m.state, d.filter(x => x.kind === 'videoinput' && x.deviceId).length,
                            d.filter(x => x.kind === 'audioinput' && x.deviceId).length].join(','))
    """

  /// Meet's device setup: permission states, a camera and a microphone with an id (1 each at most), then getUserMedia
  /// for those exact devices.
  static let meetDeviceFlowJS = """
    (async () => {
      const [c, m] = await Promise.all([navigator.permissions.query({name: 'camera'}),
                                        navigator.permissions.query({name: 'microphone'})]);
      const d = await navigator.mediaDevices.enumerateDevices();
      const cams = d.filter(x => x.kind === 'videoinput' && x.deviceId), mics = d.filter(x => x.kind === 'audioinput' && x.deviceId);
      let r;
      try {
        const s = await navigator.mediaDevices.getUserMedia({video: {deviceId: {exact: cams[0].deviceId}},
                                                              audio: {deviceId: {exact: mics[0].deviceId}}});
        r = 'ok:' + s.getTracks().map(t => t.kind).sort().join(',');
        s.getTracks().forEach(t => t.stop());
      } catch (e) { r = 'err:' + e.name; }
      return [c.state, m.state, Math.min(cams.length, 1), Math.min(mics.length, 1), r].join(',');
    })()
    """

  /// getUserMedia (camera) from a frame of `url` allowed to use it inside the page: its result.
  static func framedCameraJS(_ url: URL) -> String {
    """
    new Promise(res => {
      const f = document.createElement('iframe');
      f.allow = 'camera; microphone';
      f.src = '\(url.absoluteString)';
      window.addEventListener('message', e => { if (e.source === f.contentWindow) { f.remove(); res(String(e.data)); } });
      f.onload = () => f.contentWindow.postMessage('cam', '*');
      document.body.appendChild(f);
    })
    """
  }

  /// `h`'s site, as camera / microphone permission is kept for it.
  func mediaSite(_ h: any BrowserHandle) -> URL? {
    guard let url = h.state.url, let scheme = url.scheme, let host = url.host() else { return nil }
    return URL(string: "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")/")
  }

  /// Forgets the camera / microphone answer for `h`'s site, so the next request prompts.
  func forgetMediaPermission(_ h: any BrowserHandle) {
    guard let site = mediaSite(h) else { return }
    for kind in [ContentSettingKind.camera, .microphone] {
      engine.setContentSetting(kind, origin: site, value: .default, profile: h.profile)
    }
  }

  /// getUserMedia video (fake camera; the microphone needs macOS permission for the build), kept 1.5 s:
  /// "ok:<video tracks>/<audio tracks>/<all still live after 1.5 s>" or "err:<name>: <message>".
  var gumJS: String {
    "navigator.mediaDevices.getUserMedia({video: true}).then(s => new Promise(res => setTimeout(() => { const r = 'ok:' + s.getVideoTracks().length + '/' + s.getAudioTracks().length + '/' + s.getTracks().every(t => t.readyState === 'live'); s.getTracks().forEach(t => t.stop()); res(r); }, 1500)), e => 'err:' + e.name + ': ' + e.message)"
  }
}

extension SelfTestRunner {
  /// getUserMedia (fake camera) in `h`: the app's media handler must see the request (camera), grant it after
  /// `answerAfter` seconds (after `beforeAnswer`, when given); the stream must be live 1.5 s later and the capture
  /// state must follow (on, then off).
  func mediaCaptureCheck(_ h: any BrowserHandle, answerAfter: Double,
                         beforeAnswer: (@MainActor () async -> Void)? = nil) async -> (ok: Bool, detail: String) {
    forgetMediaPermission(h)  // an earlier check's Allow stays for the site: this one must be asked
    var seen: [String] = []
    harness.mediaHandler = { req in
      seen.append(req.kinds.map { "\($0)" }.sorted().joined(separator: "+"))
      if answerAfter <= 0 && beforeAnswer == nil {
        req.respond(allowed: req.kinds, remember: false)
      } else {
        Task { @MainActor in
          await beforeAnswer?()
          if answerAfter > 0 { try? await Task.sleep(nanoseconds: UInt64(answerAfter * 1_000_000_000)) }
          req.respond(allowed: req.kinds, remember: false)
        }
      }
    }
    defer { harness.mediaHandler = nil }
    var cameraOn = false
    let watch = Task { @MainActor in
      while !Task.isCancelled {
        if h.state.isCapturingCamera { cameraOn = true }
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    let raw = await eval(h, gumJS, gesture: true)
    watch.cancel()
    let off = await waitUntil(3) { !h.state.isCapturingCamera }
    // eval returns JSON ("ok:1\/0\/true" — JSON may escape '/'): decode before comparing.
    let res = raw.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) as? String } ?? raw
    let ok = seen == ["camera"] && res == "ok:1/0/true" && cameraOn && off
    return (ok, "request kinds=\(seen) answered after \(answerAfter) s → \(res ?? "nil"); capturing camera seen=\(cameraOn), off after stop=\(off)")
  }

  /// getDisplayMedia in `h`: the request reaches the app's handler as screen video (the same respond path, incl. the
  /// macOS Screen Recording request, as Dew tabs); denied here → NotAllowedError.
  func screenCaptureRequestCheck(_ h: any BrowserHandle) async -> (ok: Bool, detail: String) {
    var seen: [String] = []
    harness.mediaHandler = { req in
      seen.append(req.kinds.map { "\($0)" }.sorted().joined(separator: "+"))
      req.respond(allowed: [], remember: false)
    }
    defer { harness.mediaHandler = nil }
    let res = await eval(h, "navigator.mediaDevices.getDisplayMedia({video: true}).then(s => { s.getTracks().forEach(t => t.stop()); return 'ok'; }, e => 'err:' + e.name)", gesture: true)
    let ok = seen.first?.contains("screenVideo") == true && res == "\"err:NotAllowedError\""
    return (ok, "request kinds=\(seen) → \(res ?? "nil")")
  }
}

// MARK: gumloop — getUserMedia answered after a delay, repeated (the "Failed due to shutdown" AbortError)

extension SelfTestRunner {
  /// Chrome's "browser startup complete" (first visible tab loaded-idle, else a 3 min failsafe), seen through its
  /// UMA histogram over the page's DevTools session. Chrome refreshes its macOS camera/microphone permission cache
  /// right after it (a BEST_EFFORT task).
  func chromeStartupComplete(_ h: any BrowserHandle) async -> Bool {
    let (res, _) = await DewEngineBootstrap.devTools(h, method: "Browser.getHistogram",
                                                       params: "{\"name\":\"Startup.BrowserStartupCompleteReason\"}")
    return res != nil
  }

  var downloadDangerPatchApplied: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains("download-danger-verdicts") }
  }

  var noDownloadUIPatchApplied: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains("no-download-ui-without-toolbar") }
  }

  /// Chrome's own windows have no tab strip, toolbar, location bar, bookmark bar or infobars (patch 0019).
  var noChromeTopUIPatchApplied: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains("chrome-windows-without-top-ui") }
  }

  /// Chromium never asks accounts.google.com/ListAccounts (patch 0020, with `--no-gaia-list-accounts`).
  var noListAccountsPatchApplied: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains("no-gaia-list-accounts") }
  }

  /// Extension update checks carry no usage data (patch 0079, with `--dew-strip-extension-update-data`).
  var stripExtensionUpdateDataPatchApplied: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains("extension-update-checks-without-usage-data") }
  }

  /// The startup-cache getUserMedia race's fix is in this engine: Chromium patch 0003 on 154; Chromium 156 has it
  /// itself (`PermissionManager::OnPermissionChanged` skips a subscription still being added).
  var permissionReentrancyFixed: Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    let major = SiteUserAgent.chromeMajorVersion(in: engine.versionDescription) ?? 0
    return patches.contains { $0.contains("permission-subscription-reentrancy") } || major >= 156
  }

  /// The startup-cache race: without Chromium patch 0003 (154; fixed in Chromium 156 itself), the first camera
  /// (microphone) permission-status query after Chrome's macOS media permission cache changed notifies observers
  /// re-entrantly; when that query is a new stream's permission subscription, MediaStreamManager cancels the stream
  /// ("AbortError: Failed due to shutdown"). Checks that don't test that race settle the cache first: wait for startup
  /// complete + the refresh, then one status query per type takes the pending notification. Returns a detail string.
  @discardableResult
  func settleMediaPermissionCache(_ h: any BrowserHandle) async -> String {
    let t0 = Date()
    var complete = await chromeStartupComplete(h)
    let wasComplete = complete
    while !complete && Date().timeIntervalSince(t0) < 20 {
      await sleepSeconds(0.25)
      complete = await chromeStartupComplete(h)
    }
    if !wasComplete && complete { await sleepSeconds(1.5) }
    let q = await eval(h, "Promise.all(['camera', 'microphone'].map(n => navigator.permissions.query({name: n}).then(s => s.state, e => 'err'))).then(a => a.join(','))")
    return "startup complete=\(complete)\(wasComplete ? " (already)" : "") after \(Int(Date().timeIntervalSince(t0) * 1000)) ms, status query=\(q ?? "nil")"
  }

  /// SELFTEST_GUM_N (default 20) × each delay in SELFTEST_GUM_DELAYS (default "0,0.5,2,5" s): a fresh Dew tab on
  /// popups.html, then getUserMedia (fake camera) answered after the delay. First, in a fresh app (gumloop run
  /// alone), `gum-startup-race` forces the startup-cache race: the first stream is answered once Chrome's startup
  /// completed and its media permission cache refreshed; it passes only with the fix (patch 0003 on 154, Chromium 156
  /// itself).
  func suiteGumLoop() async {
    let env = ProcessInfo.processInfo.environment
    let n = Int(env["SELFTEST_GUM_N"] ?? "") ?? 20
    let delays = (env["SELFTEST_GUM_DELAYS"] ?? "0,0.5,2,5").split(separator: ",").compactMap { Double($0) }
    if let wait = Double(env["SELFTEST_GUM_WAIT"] ?? "") { await sleepSeconds(wait) }  // e.g. to attach a debugger
    let patched = permissionReentrancyFixed
    notes.append("permission re-entrancy fix (patch 0003, or Chromium 156 itself) in this engine: \(patched)")

    // The race (cold): the gUM request queries the camera status before the cache refresh; the answer comes after.
    let cold = harness.newTab(url: fixture("popups.html?gum=cold"))
    _ = await waitLoaded(cold.handle)
    // Chrome's device status: always "allowed" with fake capture devices, else the build's macOS camera permission.
    let fakeDevices = harness.options.passthroughSwitches["real-media"] == nil
    let camera = DewEngineBootstrap.systemMediaPermissions()["camera"] ?? "?"
    if await chromeStartupComplete(cold.handle) {
      envBlocked("gum-startup-race", "Chrome startup already complete before the first getUserMedia (run gumloop alone in a fresh app)")
    } else if !fakeDevices && camera != "authorized" {
      envBlocked("gum-startup-race", "real devices and macOS camera permission for this build is \(camera): Chrome's cache refresh doesn't change the device status, no race")
    } else {
      var waited = "?"
      let r = await mediaCaptureCheck(cold.handle, answerAfter: 0) {
        let t0 = Date()
        var complete = false
        while !complete && Date().timeIntervalSince(t0) < 30 {
          complete = await self.chromeStartupComplete(cold.handle)
          if !complete { await sleepSeconds(0.1) }
        }
        await sleepSeconds(1.0)  // the cache refresh (BEST_EFFORT task) lands
        // Control (SELFTEST_GUM_RACE_PROBE=1): a status query before answering takes the pending notification.
        let probe = env["SELFTEST_GUM_RACE_PROBE"] == "1"
          ? " after a status query (\(await self.eval(cold.handle, "navigator.permissions.query({name: 'camera'}).then(s => s.state)") ?? "nil"))" : ""
        waited = "answered \(Int(Date().timeIntervalSince(t0) * 1000)) ms after the request (startup complete=\(complete))\(probe)"
      }
      check("gum-startup-race", r.ok, "\(waited); re-entrancy fix=\(patched); \(r.detail)")
    }
    cold.handle.close(force: true)
    _ = await waitUntil(3) { self.harness.tabs.allSatisfy { $0.handle !== cold.handle } }

    let warm = harness.newTab(url: fixture("popups.html?gum=settle"))
    _ = await waitLoaded(warm.handle)
    notes.append("settle: " + (await settleMediaPermissionCache(warm.handle)))
    warm.handle.close(force: true)
    _ = await waitUntil(3) { self.harness.tabs.allSatisfy { $0.handle !== warm.handle } }

    for delay in delays {
      var failures: [String] = []
      for i in 0..<n {
        let t = harness.newTab(url: fixture("popups.html?gum=\(i)"))
        _ = await waitLoaded(t.handle)
        let r = await mediaCaptureCheck(t.handle, answerAfter: delay)
        if !r.ok { failures.append("#\(i): \(r.detail)") }
        t.handle.close(force: true)
        _ = await waitUntil(3) { self.harness.tabs.allSatisfy { $0.handle !== t.handle } }
      }
      check("gumloop-\(delay)s-\(n)x", failures.isEmpty, "\(n - failures.count)/\(n) ok" + (failures.isEmpty ? "" : " | " + failures.prefix(4).joined(separator: " || ")))
    }
  }
}

// MARK: isoext — extensions in a workspace with separate cookies (isolated profile)

extension SelfTestRunner {
  /// Installs `id` into the shared profile through the real Chrome Web Store page (network): "Add to Dew" →
  /// onInstallRequest (approved) → Chrome's flow with its dialog accepted by the engine.
  func installSharedFromWebStore(_ id: String) async -> (ok: Bool, detail: String) {
    let ext = engine.extensions
    if ext.installed.contains(where: { $0.id == id }) { return (true, "already installed") }
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0); $0.respond(install: requests.count == 1) }  // a slow handler may ask twice
    defer { ext.onInstallRequest = nil }
    let tab = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(id)")!)
    defer { tab.handle.close(force: true) }
    let loaded = await waitStoreLoaded(tab.handle)
    _ = await evalWait(tab.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                       equals: "true", timeout: 15)
    _ = await evalWait(tab.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    // The store's button can be there before its handler is: click again until it asks (at most 3 times).
    var click: String?
    for _ in 0..<3 where requests.isEmpty {
      click = await eval(tab.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", gesture: true)
      _ = await waitUntil(6) { !requests.isEmpty }
    }
    let installed = await waitUntil(60) { ext.installed.contains { $0.id == id } }
    return (installed, "loaded=\(loaded) click=\(click ?? "nil") requests=\(requests.count)")
  }

  /// Waits until the engine finished `count` isolated-profile syncs; returns the profile's last report.
  /// quitinstall (run it alone, last): Web Store installs the engine makes itself (Chromium patch 0035).
  /// - An answer that doesn't come in time (here a 0.01 s deadline): the install answers "timed out", once, and the next
  ///   extension job runs (the one below); the engine's late answer is ignored.
  /// - One still downloading when the app quits: its profile goes with Chrome's shutdown under the install, and the
  ///   run's shutdown report (no crash, CefShutdown's time) is the check. Google Translate, asked with its own name only.
  func suiteQuitMidInstall() async {
    let ext = engine.extensions
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    if !ext.installed.contains(where: { $0.id == uBOL }) {
      setenv("DEW_ENGINE_PROFILE_INSTALL_TIMEOUT", "0.01", 1)
      let t0 = Date()
      let timed = await ext.installFromWebStore(uBOL, manifest: #"{"name": "uBlock Origin Lite", "manifest_version": 3, "version": "0.0.0"}"#,
                                                name: "uBlock Origin Lite")
      unsetenv("DEW_ENGINE_PROFILE_INSTALL_TIMEOUT")
      check("quitinstall-deadline", !timed.installed && timed.result.contains("timed out"),
            "\(timed.result) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    }
    let id = "aapbdbdomjkkjkaonfhkkikfgjllcleb"
    guard !ext.installed.contains(where: { $0.id == id }) else {
      return envBlocked("quitinstall-started", "Google Translate is installed already")
    }
    let manifest = #"{"name": "Google Translate", "manifest_version": 3, "version": "0.0.0"}"#
    Task { @MainActor in _ = await ext.installFromWebStore(id, manifest: manifest, name: "Google Translate") }
    // Quits as soon as the engine has started it (its log line), while the CRX is on its way.
    let logURL = harness.options.dataDirectory.appendingPathComponent("Chromium/dew-engine.log")
    let started = await waitUntil(15) {
      ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").contains("installing \(id) from the Web Store into")
    }
    check("quitinstall-started", started && !ext.installed.contains { $0.id == id },
          "started=\(started) installed before the quit=\(ext.installed.contains { $0.id == id })")
  }

  func waitIsolatedSync(after count: Int, profileID: String, timeout: TimeInterval) async -> [String]? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let s = DewEngineBootstrap.isolatedExtensionSyncState(engine)
      if s.count > count { return s.reports[profileID] }
      await sleepSeconds(0.25)
    }
    return nil
  }

  /// A workspace with separate cookies gets the extensions active there: the probe (unpacked) and uBlock Origin Lite
  /// (Web Store, network) are installed into its isolated profile when the profile loads, the probe's content script
  /// runs in its pages, its popup runs in that profile, Chrome-created tabs carry that profile, a private page on the
  /// profile runs the profile's copy (patch 0010), a scope change disables the copy, and uninstalling from the shared
  /// profile removes it.
  func suiteIsolatedExtensions() async {
    let ext = engine.extensions
    let profileID = UUID().uuidString  // a workspace id
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    var probeID: String?
    do { probeID = try await ext.loadUnpacked(at: probeExtensionURL) } catch { notes.append("loadUnpacked error: \(error)") }
    let store = await installSharedFromWebStore(uBOL)
    check("isoext-shared-setup", probeID != nil && store.ok, "probe=\(probeID ?? "nil") uBOL: \(store.detail) shared=\(ext.installed.map { "\($0.name)@\($0.version)" })")
    guard let probeID else { return }
    let storeID: String? = store.ok ? uBOL : nil
    var desired: Set<String> = Set([probeID] + (storeID.map { [$0] } ?? []))
    let goneProfileID = UUID().uuidString  // a workspace whose profile is deleted while its copy downloads (1b)
    ext.isolatedProfileExtensions = { id in id == profileID ? desired : id == goneProfileID ? [uBOL] : [] }
    defer { ext.isolatedProfileExtensions = nil }

    // 1. The workspace's first page loads its profile → the engine syncs on its own.
    let before = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
    let t0 = Date()
    var mirrorKeyWindows: [String] = []
    let mirrorKeyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
      let window = note.object as? NSWindow
      MainActor.assumeIsolated {
        guard let window, window.className.contains("NativeWidget") || DewEngineBootstrap.isGhostWindow(window) else { return }
        mirrorKeyWindows.append(window.className)
      }
    }
    let t = harness.newTab(url: fixture("basic.html?iso=1"), profile: .isolated(id: profileID))
    _ = await waitLoaded(t.handle)
    let report = await waitIsolatedSync(after: before, profileID: profileID, timeout: 180)
    NotificationCenter.default.removeObserver(mirrorKeyObserver)
    check("isoext-background-sync-keeps-key-window", mirrorKeyWindows.isEmpty,
          "Chrome key-window changes during automatic mirror: \(mirrorKeyWindows)")
    metrics["isoext.firstSyncMs"] = Date().timeIntervalSince(t0) * 1000
    var list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
    let probeCopy = list.first { $0.id == probeID }
    let storeCopy = list.first { $0.id == uBOL }
    check("isoext-installed-on-profile-load", report != nil && probeCopy?.isEnabled == true && (storeID == nil || storeCopy?.isEnabled == true),
          "in \(Int(Date().timeIntervalSince(t0) * 1000)) ms; isolated=\(list.map { "\($0.name)@\($0.version) en=\($0.isEnabled) unpacked=\($0.isUnpacked)" }) report=\(report ?? [])")

    // 1a. The store copy came straight from the store, with no page in the profile (Chromium patch 0035), and nothing is
    //     left in Chromium's download folder once it's in (the CRX goes with the install).
    if storeID != nil {
      let downloads = harness.options.dataDirectory.appendingPathComponent("Chromium/Webstore Downloads", isDirectory: true)
      var left: [String] = []
      _ = await waitUntil(10) {
        left = ((try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? []).filter { $0.hasSuffix(".crx") }
        return left.isEmpty
      }
      let direct = report?.contains { $0.contains("from the Web Store, directly: installed") } ?? false
      check("isoext-store-copy-direct-nothing-left", direct && left.isEmpty, "direct=\(direct) left=\(left) report=\(report ?? [])")

      // 1b. A workspace's profile deleted while its copy downloads: that sync ends once (installed, or the profile gone),
      //     and the engine goes on (the next check runs).
      let c = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
      let g = harness.newTab(url: fixture("basic.html?iso=gone"), profile: .isolated(id: goneProfileID))
      _ = await waitLoaded(g.handle)
      // The profile's load starts its sync after the scheduler's 400 ms coalescing; the copy takes about a second.
      await sleepSeconds(0.7)
      g.handle.close(force: true)
      let t2 = Date()
      await engine.deleteProfileData(.isolated(id: goneProfileID))
      let goneReport = await waitIsolatedSync(after: c, profileID: goneProfileID, timeout: 60)
      check("isoext-profile-deleted-mid-install", goneReport != nil,
            "deleted in \(Int(Date().timeIntervalSince(t2) * 1000)) ms; report=\(goneReport ?? ["none in 60 s"])")
    }

    // 2. Content script of the copy runs in the workspace's pages (and messages its own service worker).
    progress("isoext: reload the isolated tab")
    t.handle.load(fixture("basic.html?iso=2"))
    let reloaded = await waitLoaded(t.handle)
    progress("isoext: reloaded=\(reloaded) url=\(t.handle.state.url?.absoluteString ?? "nil")")
    let cs = await evalWait(t.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 8)
    let resp = await evalWait(t.handle, "!!document.documentElement.getAttribute('data-dewprobe-resp')", equals: "true", timeout: 8)
    check("isoext-content-script-runs", cs == "\"cs-ran\"" && resp == "true", "cs=\(cs ?? "nil") resp=\(resp ?? "nil")")

    // 3. The action popup runs in the tab's profile: its storage write reaches the isolated tab's content script.
    var popupProfile = "nil"
    var popupReached = "nil"
    progress("isoext: open the probe's popup for the isolated tab")
    if let p = try? await ext.openAction(probeID, for: t.handle, presentation: .hosted) {
      progress("isoext: popup opened")
      let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
      pw.isReleasedWhenClosed = false
      p.view.frame = pw.contentView!.bounds
      pw.contentView!.addSubview(p.view)
      pw.orderFront(nil)
      p.setVisible(true)
      popupProfile = "\(p.profile)"
      popupReached = await evalWait(t.handle, "!!document.documentElement.getAttribute('data-dewprobe-popup')", equals: "true", timeout: 8) ?? "nil"
      // 4. A tab the extension creates is labeled with the workspace's profile (after the post-install quiet time).
      await sleepSeconds(9)
      let n = harness.unparented.count
      _ = await eval(p, "chrome.tabs.create({url: \(jsString(fixture("basic2.html?iso=created").absoluteString))}).then(t => t.id)")
      let created = await waitUntil(8) { self.harness.unparented.count > n }
      let createdProfile = created ? "\(harness.unparented.last!.profile)" : "none"
      check("isoext-chrome-created-tab-profile", created && createdProfile == "\(ProfileKind.isolated(id: profileID))", "created=\(created) profile=\(createdProfile)")
      if created { harness.unparented.last?.close(force: true) }
      p.close(force: true)
      pw.orderOut(nil)
    }
    check("isoext-popup-in-tab-profile", popupProfile == "\(ProfileKind.isolated(id: profileID))" && popupReached == "true",
          "popup profile=\(popupProfile) storage write seen by the isolated tab=\(popupReached)")

    // 3b. A private page of a workspace on this profile is an off-the-record child of it (Chromium patch 0010), as
    //     Chrome's incognito is a profile's: the profile's own copy of the probe runs there once opened on the page
    //     (allowed in incognito in that profile, the page loaded again), and its popup runs in that profile and acts on
    //     the page. Without the patch the page is a child of the shared profile: not checked.
    if DewEngineBootstrap.diagnostics(engine)["offTheRecordOfProfile"] as? Bool == true {
      let privateProfile = ProfileKind.incognito(id: UUID().uuidString, parent: profileID)
      let pp = harness.newTab(url: fixture("basic.html?isoprivate=1"), profile: privateProfile, select: false)
      _ = await waitLoaded(pp.handle)
      await sleepSeconds(1.5)
      let csBefore = await eval(pp.handle, "document.documentElement.getAttribute('data-dewprobe')") ?? "nil"
      let t1 = Date()
      let popup = try? await ext.openAction(probeID, for: pp.handle, presentation: .hosted)
      let cs = await evalWait(pp.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 15)
      var privatePopupProfile = "nil", seen = "nil"
      if let p = popup {
        let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        pw.isReleasedWhenClosed = false
        p.view.frame = pw.contentView!.bounds
        pw.contentView!.addSubview(p.view)
        pw.orderFront(nil)
        p.setVisible(true)
        privatePopupProfile = "\(p.profile)"
        seen = await evalWait(pp.handle, "!!document.documentElement.getAttribute('data-dewprobe-popup')", equals: "true", timeout: 10) ?? "nil"
        p.close(force: true)
        pw.orderOut(nil)
      }
      check("isoext-private-page-is-the-profiles",
            pp.handle.profile == privateProfile && csBefore == "null" && cs == "\"cs-ran\""
              && privatePopupProfile == "\(ProfileKind.isolated(id: profileID))" && seen == "true",
            "page=\(pp.handle.profile) cs before=\(csBefore) after=\(cs ?? "nil") in \(Int(Date().timeIntervalSince(t1) * 1000)) ms "
              + "popup profile=\(privatePopupProfile) popup acted on the page=\(seen)")
      pp.handle.close(force: true)
    } else {
      notes.append("isoext: engine without Chromium patch 0010: a private page on the profile isn't checked")
    }

    // 5. Scope change: only the probe stays active in the workspace → the store copy is disabled, not removed.
    if let storeID {
      desired = [probeID]
      let c = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
      ext.isolatedProfileExtensionsDidChange()
      let r = await waitIsolatedSync(after: c, profileID: profileID, timeout: 60)
      list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
      let copy = list.first { $0.id == storeID }
      check("isoext-scope-disables-copy", copy != nil && copy?.isEnabled == false, "copy=\(copy.map { "en=\($0.isEnabled)" } ?? "nil") report=\(r ?? [])")

      // 6. Uninstalled from the shared profile → removed from the workspace's profile.
      let c2 = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
      try? await ext.uninstall(storeID)
      let r2 = await waitIsolatedSync(after: c2, profileID: profileID, timeout: 60)
      list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
      check("isoext-uninstall-propagates", !ext.installed.contains { $0.id == storeID } && !list.contains { $0.id == storeID },
            "shared has it=\(ext.installed.contains { $0.id == storeID }) isolated=\(list.map(\.name)) report=\(r2 ?? [])")
    }
    // 7. "Add to Dew" on the Web Store inside the workspace: installed there (the page's own flow) and mirrored
    //    into the shared profile, so Dew lists it and scopes it.
    if storeID != nil {
      var requests = 0
      ext.onInstallRequest = { requests += 1; $0.respond(install: requests == 1) }  // a slow handler may ask twice
      t.handle.load(URL(string: "https://chromewebstore.google.com/detail/\(uBOL)")!)
      _ = await waitStoreLoaded(t.handle)
      _ = await evalWait(t.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                         equals: "true", timeout: 15)
      _ = await evalWait(t.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
      // The store's button can be there before its handler is: click again until it asks (at most 3 times).
      var click: String?
      for _ in 0..<3 where requests == 0 {
        click = await eval(t.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", gesture: true)
        _ = await waitUntil(6) { requests > 0 }
      }
      let inShared = await waitUntil(90) { ext.installed.contains { $0.id == uBOL } }
      for _ in 0..<60 {  // the page's own install in the workspace's profile may finish after the mirror
        list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
        if list.contains(where: { $0.id == uBOL }) { break }
        await sleepSeconds(0.5)
      }
      check("isoext-install-in-workspace-mirrors-to-shared", inShared && list.contains { $0.id == uBOL } && requests >= 1,
            "click=\(click ?? "nil") requests=\(requests) shared=\(inShared) isolated=\(list.map(\.name))")
      ext.onInstallRequest = nil
      if inShared { try? await ext.uninstall(uBOL) }
      // 8. The same from a store page behind another in the workspace (no window: Chrome's dialog is a sheet of the
      //    page's own Chrome window), once the uninstall has left the workspace's profile too.
      var goneThere = false
      for _ in 0..<120 {
        list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
        if !ext.installed.contains(where: { $0.id == uBOL }) && !list.contains(where: { $0.id == uBOL }) { goneThere = true; break }
        await sleepSeconds(0.5)
      }
      if goneThere {
        await installFromStorePageBehind(uBOL, profile: .isolated(id: profileID), prefix: "isoext")
        list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
        check("isoext-page-behind-installed-in-workspace", list.contains { $0.id == uBOL }, "isolated=\(list.map(\.name))")
        if ext.installed.contains(where: { $0.id == uBOL }) { try? await ext.uninstall(uBOL) }
      } else {
        check("isoext-page-behind-setup", false, "uBOL still installed: shared=\(ext.installed.contains { $0.id == uBOL }) isolated=\(list.map(\.name))")
      }
    }
    let stray = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidgetMacNSWindow") }
    check("isoext-no-visible-chrome-dialog", stray.isEmpty, "stray=\(stray.map { "\($0.className) \($0.frame)" })")
    try? await ext.uninstall(probeID)
    t.handle.close(force: true)
  }
}

// MARK: dashlane — a password manager extension's in-page menu (Dashlane's dropdown missing on a forum)

extension SelfTestRunner {
  /// Dashlane (Web Store, or SELFTEST_DASHLANE_DIR unpacked) on login pages: after a trusted click into the email
  /// field, Chrome shows Dashlane's webcard (logged out: "Unlock Dashlane to log in") — a chrome-extension:// frame in
  /// a page-level host. Checks the content script ran (fields classified), the click reached the page as trusted
  /// focus, the webcard frame exists and paints (teal button pixels). Without a key host window (background mode)
  /// the page has no focus: then a missing webcard is ENV.
  func suiteDashlane() async {
    let env = ProcessInfo.processInfo.environment
    let ext = engine.extensions
    let dashlaneStoreID = "fdjamakpfbbddfjaooikfcpapjohcfmg"
    var dashID: String?
    if let dir = env["SELFTEST_DASHLANE_DIR"] {
      dashID = try? await ext.loadUnpacked(at: URL(fileURLWithPath: dir))
    } else {
      let r = await installSharedFromWebStore(dashlaneStoreID)
      dashID = r.ok ? dashlaneStoreID : nil
      notes.append("Dashlane from the Web Store: \(r.detail)")
    }
    check("dashlane-installed", dashID != nil, "id=\(dashID ?? "nil") installed=\(ext.installed.map { "\($0.name)@\($0.version)" })")
    guard let dashID else { return }
    await sleepSeconds(3)  // service worker start
    // Dashlane opens its onboarding page in a tab of its own after the install, at a moment of its own: arriving after a
    // login page opened, it came in front and took the page's focus or the capture (measured twice, 2026-11-17). Waited
    // for (up to 10 s) and closed first.
    let onboardingPrefix = "chrome-extension://\(dashID)/"
    @MainActor func onboarding() -> [HarnessTab] { harness.tabs.filter { ($0.handle.state.url?.absoluteString ?? "").hasPrefix(onboardingPrefix) } }
    _ = await waitUntil(10) { !onboarding().isEmpty }
    let onboardingTabs = onboarding()
    for tab in onboardingTabs { tab.handle.close(force: true) }
    notes.append("Dashlane onboarding tabs closed before the login pages: \(onboardingTabs.count)")
    var pages: [(String, URL)] = [("fixture", fixture("login.html"))]
    for u in (env["SELFTEST_DASHLANE_URLS"] ?? "https://account.ycombinator.com/").split(separator: ",") {
      if let url = URL(string: String(u)) { pages.append((url.host ?? "page", url)) }
    }
    let stateJS = "JSON.stringify({classified: document.querySelectorAll('[data-kwimpalastatus]').length, hosts: [...document.querySelectorAll('[data-dashlanecreated]')].map(e => { const r = e.getBoundingClientRect(); return e.tagName + ' ' + Math.round(r.width) + 'x' + Math.round(r.height) + '@' + Math.round(r.left) + ',' + Math.round(r.top); }), hasFocus: document.hasFocus(), active: document.activeElement ? document.activeElement.tagName + '#' + document.activeElement.id : null, focus: window.__focus || null})"
    let fieldJS = "(() => { const sel = 'input[type=email],input[autocomplete~=username],input[autocomplete~=email],input[name*=email i],input[name*=user i],input[id*=email i],input[type=text]'; const el = [...document.querySelectorAll(sel)].find(e => e.offsetWidth > 0 && e.offsetHeight > 0); if (!el) return null; const r = el.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()"
    let focusJS = "window.__focus = window.__focus || (() => { const f = {focusin: 0, trusted: 0, pointerdown: 0}; document.addEventListener('focusin', e => { f.focusin++; if (e.isTrusted) f.trusted++; }, true); document.addEventListener('pointerdown', () => f.pointerdown++, true); return f; })(); true"
    for (name, url) in pages {
      let t = harness.newTab(url: url)
      let loaded = await waitLoaded(t.handle, timeout: 30)
      await sleepSeconds(3)  // content scripts run at document_end, then classify fields
      _ = await eval(t.handle, focusJS)
      let pos = await eval(t.handle, fieldJS)
      let xy = (pos ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").compactMap { Double($0) }
      if xy.count == 2 {
        for type in ["mouseMoved", "mousePressed", "mouseReleased"] {
          _ = await DewEngineBootstrap.devTools(t.handle, method: "Input.dispatchMouseEvent",
                                                  params: "{\"type\":\"\(type)\",\"x\":\(xy[0]),\"y\":\(xy[1]),\"button\":\"left\",\"clickCount\":1}")
        }
      }
      // The webcard iframe lives in a closed shadow root and is out of process: Page.getFrameTree and page scripts
      // don't see it (the 0×0 `data-dashlanecreated` host is normal), DOM.getDocument(pierce) does.
      let (sized, frames) = await DashlaneWebcardProbe.waitForSizedFrame(t.handle, timeout: 8)
      await sleepSeconds(0.6)  // fade-in
      let state = await eval(t.handle, stateJS) ?? "nil"
      let image = capture("dashlane-\(name)")
      let region = sized.flatMap { f in image.flatMap { DashlaneWebcardProbe.imageRect(f.rect, handle: t.handle, image: $0) } }
      let teal = region.map { DashlaneWebcardProbe.tealPixels(image, in: $0) } ?? 0
      let webcard = sized != nil
      let decoded = (try? JSONSerialization.jsonObject(with: Data(state.utf8), options: .fragmentsAllowed) as? String)
        .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
      let hasFocus = decoded?["hasFocus"] as? Bool ?? false
      let detail = "loaded=\(loaded) field=\(pos ?? "nil") state=\(state) webcardFrames=\(frames) tealPixels=\(teal) keyWindow=\(harness.window.isKeyWindow) appActive=\(NSApp.isActive)"
      if webcard && teal > 150 {
        check("dashlane-webcard-\(name)", true, detail)
      } else if !hasFocus && !harness.window.isKeyWindow {
        envBlocked("dashlane-webcard-\(name)", "page not focused (host window not key): " + detail)
      } else {
        check("dashlane-webcard-\(name)", false, detail)
      }
      let classified = (decoded?["classified"] as? Int ?? 0) > 0
      check("dashlane-content-script-\(name)", classified, "fields classified by Dashlane's content script: \(decoded?["classified"] ?? "nil")")
      t.handle.close(force: true)
    }
    if env["SELFTEST_DASHLANE_KEEP"] == nil { try? await ext.uninstall(dashID) }
  }
}

// MARK: profiles — incognito per page, popups in their opener's context, extensions in incognito, workspace toggles

/// Forwards a workspace profile change to the runtime, as `AppEffects` does in the app.
@MainActor
private final class ProfileToggleEffects: ActionEffects {
  weak var runtime: TabRuntime?
  func workspaceProfileDidChange(_ workspace: Workspace) { runtime?.workspaceProfileDidChange(workspace) }
}

extension SelfTestRunner {
  /// `document.cookie` of a page (decoded from the evaluation's JSON string).
  func documentCookie(_ h: any BrowserHandle) async -> String {
    let raw = await eval(h, "document.cookie") ?? ""
    return (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String) ?? raw
  }

  /// Off-the-record contexts the engine holds now.
  func incognitoContextCount() -> Int { DewEngineBootstrap.diagnostics(engine)["incognitoContexts"] as? Int ?? -1 }

  /// Profiles: two private pages never share cookies, a popup keeps its
  /// opener's context (and window.opener), contexts are released with their pages, the shared profile's extensions
  /// run in private pages (content script + messaging, action popup acting on the private page), and toggling a
  /// workspace's own profile / Incognito moves its open page to the new cookie jar (TabRuntime, as in the app).
  func suiteProfiles() async {
    let baseline = incognitoContextCount()
    let tag = String(UUID().uuidString.prefix(6)).lowercased()
    let cookie = "sgprof-a-\(tag)"

    // 1. Two private pages: separate cookie jars, and neither is the shared profile's.
    let idA = UUID().uuidString, idB = UUID().uuidString
    let a = harness.newTab(url: fixture("popups.html?inc=a"), profile: .incognito(id: idA))
    let b = harness.newTab(url: fixture("basic.html?inc=b"), profile: .incognito(id: idB))
    let shared = harness.newTab(url: fixture("basic.html?inc=shared"))
    _ = await waitLoaded(a.handle)
    _ = await waitLoaded(b.handle)
    _ = await waitLoaded(shared.handle)
    _ = await eval(a.handle, "document.cookie = '\(cookie)=1; path=/'; true")
    let inA = await documentCookie(a.handle), inB = await documentCookie(b.handle), inShared = await documentCookie(shared.handle)
    let jarA = await engine.allCookies(profile: .incognito(id: idA)).map(\.name)
    let jarB = await engine.allCookies(profile: .incognito(id: idB)).map(\.name)
    let jarShared = await engine.allCookies(profile: .shared).map(\.name)
    check("incognito-pages-separate-jars",
          inA.contains(cookie) && !inB.contains(cookie) && !inShared.contains(cookie) && jarA.contains(cookie) && !jarB.contains(cookie)
            && !jarShared.contains(cookie),
          "a=\(inA) b=\(inB) shared=\(inShared) jarA=\(jarA) jarB=\(jarB) sharedHasIt=\(jarShared.contains(cookie))")
    check("incognito-context-per-page", a.handle.profile == .incognito(id: idA) && b.handle.profile == .incognito(id: idB)
            && incognitoContextCount() == baseline + 2,
          "profiles=\(a.handle.profile) / \(b.handle.profile) contexts=\(incognitoContextCount()) baseline=\(baseline)")

    // 2. window.open from a private page: the popup is in the opener's context (cookies, window.opener).
    let before = harness.childOpens.count
    let opened = await eval(a.handle, "window.popupRef = window.open(location.origin + '/basic2.html?popup=1', 'sgprof', 'width=420,height=320'); !!window.popupRef",
                            gesture: true)
    let got = await waitUntil(6) { self.harness.childOpens.count > before }
    let child = got ? harness.childOpens.last?.child : nil
    var childCookie = "", hasOpener = "nil"
    if let child {
      _ = await waitLoaded(child)
      childCookie = await documentCookie(child)
      hasOpener = await eval(child, "!!window.opener && window.opener.location.search === '?inc=a'") ?? "nil"
    }
    check("incognito-popup-keeps-opener-context",
          opened == "true" && child?.profile == .incognito(id: idA) && childCookie.contains(cookie) && hasOpener == "true"
            && incognitoContextCount() == baseline + 2,
          "opened=\(opened ?? "nil") child=\(child.map { "\($0.profile)" } ?? "none") cookie=\(childCookie) opener=\(hasOpener) contexts=\(incognitoContextCount())")

    // 3. Extensions in private pages: off until the user opens one there (its popup, as Chrome's own "Allow in
    //    Incognito"); then the engine allows it (Chrome reloads the extension) and loads the page again. A new
    //    install keeps its first run: nothing reloads it (a reload 0.4 s after its install cost Bitwarden its inline
    //    menu).
    let ext = engine.extensions
    var probeID: String?
    do { probeID = try await ext.loadUnpacked(at: probeExtensionURL) } catch { notes.append("loadUnpacked error: \(error)") }
    if let probeID {
      let page = harness.newTab(url: fixture("basic.html?firstrun=1"), select: false)
      _ = await waitLoaded(page.handle)
      await sleepSeconds(2.5)   // the probe's first run finishes 1.5 s after onInstalled
      page.handle.reload(ignoringCache: false)
      _ = await waitLoaded(page.handle)
      let done = await evalWait(page.handle, "document.documentElement.getAttribute('data-dewprobe-firstrun') === '\"done\"'", equals: "true", timeout: 8)
      let firstRun = await eval(page.handle, "document.documentElement.getAttribute('data-dewprobe-firstrun')") ?? "nil"
      check("new-extension-first-run-not-interrupted", done == "true", "firstRun=\(firstRun)")
      page.handle.close(force: true)
      let idC = UUID().uuidString
      let c = harness.newTab(url: fixture("basic.html?inc=ext"), profile: .incognito(id: idC))
      _ = await waitLoaded(c.handle)
      await sleepSeconds(1.5)
      let before = await eval(c.handle, "document.documentElement.getAttribute('data-dewprobe')") ?? "nil"
      check("incognito-extension-off-until-opened-there", before == "null", "cs=\(before)")
      let t0 = Date()
      let popup = try? await ext.openAction(probeID, for: c.handle, presentation: .hosted)
      let cs = await evalWait(c.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 15)
      let resp = await evalWait(c.handle, "!!document.documentElement.getAttribute('data-dewprobe-resp')", equals: "true", timeout: 8)
      check("incognito-extension-content-script-after-opened-there", cs == "\"cs-ran\"" && resp == "true",
            "cs=\(cs ?? "nil") resp=\(resp ?? "nil") after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
      var popupDetail = "no popup"
      var popupOK = false
      if let p = popup {
        let pw = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        pw.isReleasedWhenClosed = false
        p.view.frame = pw.contentView!.bounds
        pw.contentView!.addSubview(p.view)
        pw.orderFront(nil)
        p.setVisible(true)
        let seen = await evalWait(c.handle, "!!document.documentElement.getAttribute('data-dewprobe-popup')", equals: "true", timeout: 10)
        let result = await eval(c.handle, "document.documentElement.getAttribute('data-dewprobe-popup')") ?? "nil"
        popupOK = seen == "true" && result.contains("inc=ext")
        popupDetail = "popup profile=\(p.profile) seen=\(seen ?? "nil") result=\(result.prefix(400))"
        p.close(force: true)
        pw.orderOut(nil)
      }
      check("incognito-extension-popup-acts-on-page", popupOK, popupDetail)
      await checkExtensionSeesPrivatePage(probeID, page: c, context: idC)
      // 3d. The same on a private page of a workspace with its own profile (patch 0010: an off-the-record child of that
      //     profile), with the profile's own copy of the extension, allowed there when its popup opens on the page.
      if DewEngineBootstrap.diagnostics(engine)["offTheRecordOfProfile"] as? Bool == true {
        let profileID = UUID().uuidString
        ext.isolatedProfileExtensions = { $0 == profileID ? [probeID] : [] }
        let synced = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
        let owner = harness.newTab(url: fixture("basic.html?iso=1"), profile: .isolated(id: profileID), select: false)
        _ = await waitLoaded(owner.handle)
        _ = await waitIsolatedSync(after: synced, profileID: profileID, timeout: 120)
        let idP = UUID().uuidString
        let pp = harness.newTab(url: fixture("basic.html?inc=ext"), profile: .incognito(id: idP, parent: profileID))
        _ = await waitLoaded(pp.handle)
        let opened = try? await ext.openAction(probeID, for: pp.handle, presentation: .hosted)
        _ = await evalWait(pp.handle, "document.documentElement.getAttribute('data-dewprobe')", equals: "\"cs-ran\"", timeout: 15)
        opened?.close(force: true)
        await checkExtensionSeesPrivatePage(probeID, page: pp, context: idP, label: "incognito-extension-separate-profile")
        pp.handle.close(force: true)
        owner.handle.close(force: true)
        ext.isolatedProfileExtensions = nil
      } else {
        notes.append("profiles: engine without Chromium patch 0010: an extension on a separate profile's private page isn't checked")
      }
      c.handle.close(force: true)
      try? await ext.uninstall(probeID)
    }

    // 4. Contexts go away with their pages; a private page opened again starts with an empty jar.
    child?.close(force: true)
    a.handle.close(force: true)
    b.handle.close(force: true)
    shared.handle.close(force: true)
    let released = await waitUntil(8) { self.incognitoContextCount() == baseline }
    let d = DewEngineBootstrap.diagnostics(engine)
    check("incognito-contexts-released", released,
          "contexts=\(incognitoContextCount()) baseline=\(baseline) created=\(d["incognitoContextsCreated"] ?? "?") released=\(d["incognitoContextsReleased"] ?? "?")")
    let tAgain = Date()
    let again = harness.newTab(url: fixture("basic.html?inc=again"), profile: .incognito(id: idA))
    _ = await waitLoaded(again.handle)
    metrics["profiles.incognitoPageLoadMs"] = Date().timeIntervalSince(tAgain) * 1000  // includes creating its OTR profile
    let tShared = Date()
    let sharedAgain = harness.newTab(url: fixture("basic.html?inc=shared-again"))
    _ = await waitLoaded(sharedAgain.handle)
    metrics["profiles.sharedPageLoadMs"] = Date().timeIntervalSince(tShared) * 1000
    sharedAgain.handle.close(force: true)
    let againCookie = await documentCookie(again.handle)
    check("incognito-reopened-page-starts-empty", again.handle.state.title == "Basic fixture" && !againCookie.contains(cookie),
          "title=\(again.handle.state.title) cookie=\(againCookie)")
    again.handle.close(force: true)
    _ = await waitUntil(5) { self.incognitoContextCount() == baseline }

    // Private pages opened and closed one after the other (each creates and destroys an OTR Chrome profile, with a
    // popup half of the time): no crash, nothing left behind, a shared page still loads.
    var churnLoaded = 0
    let churnN = Int(ProcessInfo.processInfo.environment["SELFTEST_PROFILE_CHURN"] ?? "") ?? 8
    let memBefore = E2EProcess.snapshot().footprintByClass()
    for i in 0..<churnN {
      let p = harness.newTab(url: fixture("popups.html?churn=\(i)"), profile: .incognito(id: UUID().uuidString))
      if await waitLoaded(p.handle) { churnLoaded += 1 }
      if i % 2 == 0 {
        let n = harness.childOpens.count
        _ = await eval(p.handle, "window.open(location.origin + '/basic2.html?churn-popup=\(i)', 'c\(i)', 'width=300,height=200'); true", gesture: true)
        if await waitUntil(4, { self.harness.childOpens.count > n }), let c = harness.childOpens.last?.child {
          _ = await waitLoaded(c)
          c.close(force: true)
        }
      }
      p.handle.close(force: true)
      _ = await waitUntil(5) { self.incognitoContextCount() == baseline }
    }
    await sleepSeconds(2)
    let memAfter = E2EProcess.snapshot().footprintByClass()
    metrics["profiles.churn.pages"] = Double(churnN)
    metrics["profiles.churn.mainFootprintDeltaMB"] = (memAfter["main"]?.mb ?? 0) - (memBefore["main"]?.mb ?? 0)
    metrics["profiles.churn.renderersBefore"] = Double(memBefore["renderer"]?.count ?? 0)
    metrics["profiles.churn.renderersAfter"] = Double(memAfter["renderer"]?.count ?? 0)
    let after = harness.newTab(url: fixture("basic.html?after-churn=1"))
    let afterLoaded = await waitLoaded(after.handle)
    let dc = DewEngineBootstrap.diagnostics(engine)
    check("incognito-context-churn", churnLoaded == churnN && afterLoaded && incognitoContextCount() == baseline,
          "loaded=\(churnLoaded)/\(churnN) after=\(afterLoaded) contexts=\(incognitoContextCount()) created=\(dc["incognitoContextsCreated"] ?? "?") released=\(dc["incognitoContextsReleased"] ?? "?") liveCefBrowsers=\(dc["liveCefBrowsers"] ?? "?")")
    after.handle.close(force: true)

    // 5. A profile of its own / Incognito toggled on a workspace with an open page.
    await profileToggleChecks(tag)

    // 6. Chrome's own password, autofill and Translate UI is off in every kind of profile.
    await chromiumUIPrefChecks()
  }

  /// The prefs that keep Chrome's password manager, autofill (addresses, cards) and Translate off,
  /// read from each kind of profile while a page of it is open: the shared one, a separate-cookies workspace's, a private
  /// page's, and a private page of that workspace (its off-the-record profile's parent is the workspace's).
  func chromiumUIPrefChecks() async {
    let expected: [String: Bool] = [
      "credentials_enable_service": false, "credentials_enable_autosignin": false,
      "profile.password_manager_leak_detection": false, "autofill.profile_enabled": false,
      "autofill.credit_card_enabled": false, "translate.enabled": false,
      // Off, except in a run that names its own flagged downloads (the `prompts` suite's), which keeps it on.
      "safebrowsing.enabled": DewEngineBootstrap.chromiumSwitch("safebrowsing-manual-download-blacklist") != nil,
    ]
    let isolatedID = "dew-chromium-ui-\(UUID().uuidString.prefix(8))"
    let kinds: [(String, ProfileKind)] = [
      ("shared", .shared), ("isolated", .isolated(id: isolatedID)), ("incognito", .incognito(id: UUID().uuidString)),
      ("isolated-incognito", .incognito(id: "\(isolatedID)/\(UUID().uuidString)")),
    ]
    for (label, profile) in kinds {
      let t = harness.newTab(url: fixture("basic.html?chromium-ui=\(label)"), profile: profile)
      let loaded = await waitLoaded(t.handle)
      let prefs = DewEngineBootstrap.chromiumUIPreferences(engine, profile: profile)
      let wrong = expected.keys.sorted().filter { prefs[$0] != .some(expected[$0]) }
      check("chromium-ui-prefs-off-\(label)", loaded && !prefs.isEmpty && wrong.isEmpty,
            "loaded=\(loaded) profile=\(t.handle.profile) wrong=\(wrong.map { "\($0)=\(prefs[$0].map { $0.map(String.init) ?? "unregistered" } ?? "missing")" })")
      // Anything turning one back on (an extension that controlled it going away, here a direct write) gets Dew's
      // value again on the next turn.
      let wrote = DewEngineBootstrap.setChromiumPreference(engine, "credentials_enable_service", true, profile: profile, exempt: false)
      let t0 = Date()
      let back = await waitUntil(3) { DewEngineBootstrap.chromiumUIPreferences(self.engine, profile: profile)["credentials_enable_service"] == .some(false) }
      check("chromium-ui-prefs-reapplied-\(label)", wrote && back,
            "wrote=\(wrote) back to false=\(back) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
      t.handle.close(force: true)
      _ = await waitUntil(5) { DewEngineBootstrap.isClosed(t.handle) }
      await passkeyOffCheck(label, profile)
    }
    await engine.deleteProfileData(.isolated(id: isolatedID))
  }

  /// No Chromium passkey UI in one kind of profile: passkey autofill unavailable, and a security key sign-in rejected
  /// at once with no Chromium dialog (the stand-in is the renderer's, the same for every profile; this pins it there).
  func passkeyOffCheck(_ label: String, _ profile: ProfileKind) async {
    let name = "passkey-off-\(label)"
    let t = harness.newTab(url: URL(string: altFixtures.appendingPathComponent("passkey.html").absoluteString + "?profile=\(label)")!, profile: profile)
    let loaded = await waitLoaded(t.handle)
    var settled = ""
    let cma = await evalValue(t.handle, "PublicKeyCredential.isConditionalMediationAvailable()") as? Bool
    let dialogs = await widgetsShown(linger: 1.5) {
      _ = await self.eval(t.handle, "setTimeout(() => modalGet('usb'), 0); true", gesture: true)
      settled = await self.evalWait(t.handle, "window.__passkey['get-usb'] || 'none'", equals: "\"rejected:NotAllowedError\"", timeout: 2) ?? "nil"
    }
    if !chromiumPasskeyFlows.isEmpty {
      envBlocked(name, "control (DEW_ENGINE_CHROMIUM_PASSKEYS=\(chromiumPasskeyFlows)): cma=\(cma.map(String.init) ?? "nil") get=\(settled) Chromium windows: \(describe(dialogs))")
    } else {
      check(name, loaded && cma == false && settled == "\"rejected:NotAllowedError\"" && dialogs.isEmpty,
            "loaded=\(loaded) profile=\(t.handle.profile) isConditionalMediationAvailable=\(cma.map(String.init) ?? "nil") security key get: \(settled); Chromium windows: \(dialogs.isEmpty ? "none" : describe(dialogs))")
    }
    t.handle.close(force: true)
    _ = await waitUntil(5) { DewEngineBootstrap.isClosed(t.handle) }
  }

  /// A workspace's page moves to the new cookie jar at once when its own profile / Incognito is toggled (the app's
  /// path: `BrowserActions.editWorkspace` → `TabRuntime.workspaceProfileDidChange`), and the separate profile keeps its
  /// data while it is off.
  func profileToggleChecks(_ tag: String) async {
    let savedDelegate = engine.delegate
    defer { engine.delegate = savedDelegate }
    let library = BrowserLibrary()
    let ws = Workspace(title: "Profiles self-test")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let effects = ProfileToggleEffects()
    let preferences = Preferences(defaults: UserDefaults(suiteName: "selftest-profiles-\(tag)")!)
    let actions = BrowserActions(library: library, preferences: preferences, effects: effects)
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: preferences, history: nil)
    effects.runtime = runtime
    guard let tab = actions.createTab(in: ws, url: fixture("basic.html?toggle=1"), switchToTab: true) else {
      check("toggle-setup", false, "no tab")
      return
    }
    runtime.setVisibleTabs([tab])
    /// The tab's current browser, shown in the harness and loaded.
    func shown() async -> (any BrowserHandle)? {
      guard let h = runtime.ensureBrowser(for: tab) else { return nil }
      if h.view.superview !== harness.contentHost {
        h.view.frame = harness.contentHost.bounds
        h.view.autoresizingMask = [.width, .height]
        harness.contentHost.addSubview(h.view)
      }
      h.setVisible(true)
      _ = await waitLoaded(h)
      return h
    }
    let sharedCookie = "sgjar-shared-\(tag)", isolatedCookie = "sgjar-isolated-\(tag)"
    guard let h1 = await shown() else { check("toggle-setup", false, "no browser"); return }
    _ = await eval(h1, "document.cookie = '\(sharedCookie)=1; path=/'; true")
    let c1 = await documentCookie(h1)
    check("toggle-setup", h1.profile == .shared && c1.contains(sharedCookie), "profile=\(h1.profile) cookie=\(c1)")

    actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
    let h2 = await shown()
    let c2 = h2 != nil ? await documentCookie(h2!) : ""
    check("toggle-separate-on-moves-page", h2 != nil && h2! !== h1 && h2!.profile == .isolated(id: ws.id.uuidString)
            && h2!.state.url?.query == "toggle=1" && !c2.contains(sharedCookie),
          "profile=\(h2.map { "\($0.profile)" } ?? "nil") url=\(h2?.state.url?.absoluteString ?? "nil") cookie=\(c2)")
    if let h2 { _ = await eval(h2, "document.cookie = '\(isolatedCookie)=1; path=/'; true") }

    actions.editWorkspace(ws, ownProfile: false, userInitiated: false)
    let h3 = await shown()
    let c3 = h3 != nil ? await documentCookie(h3!) : ""
    check("toggle-separate-off-back-to-shared", h3 != nil && h3! !== h2 && h3!.profile == .shared && c3.contains(sharedCookie) && !c3.contains(isolatedCookie),
          "profile=\(h3.map { "\($0.profile)" } ?? "nil") cookie=\(c3)")

    actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
    let h4 = await shown()
    let c4 = h4 != nil ? await documentCookie(h4!) : ""
    check("toggle-separate-keeps-profile-data", h4?.profile == .isolated(id: ws.id.uuidString) && c4.contains(isolatedCookie) && !c4.contains(sharedCookie),
          "profile=\(h4.map { "\($0.profile)" } ?? "nil") cookie=\(c4)")

    let contextsBefore = incognitoContextCount()
    actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
    let h5 = await shown()
    let c5 = h5 != nil ? await documentCookie(h5!) : ""
    // Off the record of the workspace's own profile (kept while private), with none of its cookies.
    check("toggle-incognito-private-page", h5?.profile == .incognito(id: tab.id.uuidString, parent: ws.id.uuidString)
            && !c5.contains(sharedCookie) && !c5.contains(isolatedCookie)
            && incognitoContextCount() == contextsBefore + 1,
          "profile=\(h5.map { "\($0.profile)" } ?? "nil") cookie=\(c5) contexts=\(incognitoContextCount())")

    runtime.unload(tab)
    _ = await waitUntil(5) { self.incognitoContextCount() == contextsBefore }
    await engine.deleteProfileData(.isolated(id: ws.id.uuidString))
    await engine.deleteWebsiteData(sites: ["127.0.0.1", "localhost"], profile: .shared)
  }

  /// "Add to Dew" on a private page (network): Chrome refuses installs off the record, so the engine installs the
  /// extension into the shared profile (the source for every workspace) and completes the page's call itself.
  func suiteProfileStore() async {
    let ext = engine.extensions
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    if ext.installed.contains(where: { $0.id == uBOL }) { try? await ext.uninstall(uBOL) }
    var requests = 0
    ext.onInstallRequest = { requests += 1; $0.respond(install: requests == 1) }  // a slow handler may ask twice
    defer { ext.onInstallRequest = nil }
    let t = harness.newTab(url: URL(string: "https://chromewebstore.google.com/detail/\(uBOL)")!, profile: .incognito(id: UUID().uuidString))
    let loaded = await waitStoreLoaded(t.handle)
    _ = await evalWait(t.handle, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)",
                       equals: "true", timeout: 15)
    let button = await evalWait(t.handle, "[...document.querySelectorAll('button')].some(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))", equals: "true", timeout: 15)
    // The store's button can be there before its handler is: click again until it asks (at most 3 times).
    var click: String?
    for _ in 0..<3 where requests == 0 {
      click = await eval(t.handle, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || '')); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", gesture: true)
      _ = await waitUntil(6) { requests > 0 }
    }
    let installed = await waitUntil(90) { ext.installed.contains { $0.id == uBOL } }
    let buttons = await eval(t.handle, "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).filter(Boolean).slice(0, 8).join('|')") ?? "nil"
    check("incognito-store-install-into-shared", installed && requests >= 1,
          "loaded=\(loaded) button=\(button ?? "nil") click=\(click ?? "nil") requests=\(requests) installed=\(installed) buttons=\(buttons)")
    let stray = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidgetMacNSWindow") }
    check("incognito-store-no-visible-chrome-dialog", stray.isEmpty, "stray=\(stray.map { "\($0.className) \($0.frame)" })")
    t.handle.close(force: true)
    if installed { try? await ext.uninstall(uBOL) }
  }
}

/// An answer a check waits for with a deadline (the call itself may never come back).
@MainActor final class SelfTestAnswer {
  var value: String?
}

// MARK: engineupgrade — data an older engine wrote, opened by a newer one (Tests/Fixtures/engine/run-upgrade-selftest.sh)

extension SelfTestRunner {
  /// One launch of the engine-move test, which runs across two apps on one data folder (the script drives them):
  /// `DEW_ENGINEUPGRADE_PHASE=seed` (the outgoing engine) puts a persistent cookie and the probe extension in Personal's
  /// profile and in a separate-cookies workspace's; `=check` (the incoming engine: no installs, no extension sync) reads
  /// them back and expects them `DEW_ENGINEUPGRADE_EXPECT=kept` (default) or `lost`, or `observe`s which (the launch the
  /// script runs with the cookie key protection on and no choice, as 0.0.102 to 0.0.105 ran: an engine without patch 0028
  /// deletes what the older one wrote, one with it keeps it). An `observe` launch then sets a cookie of its own in both
  /// profiles, as browsing on such a Dew did, and `DEW_ENGINEUPGRADE_AFTER=1` (the next launch) requires them: data that
  /// engine wrote must outlive a later launch. A page that didn't load, a read that failed or a separate-cookies
  /// profile whose list couldn't be read fails the check, kept or lost.
  func suiteEngineUpgrade() async {
    let ext = engine.extensions
    let profileID = "6501066C-0000-4000-8000-00000000E0E0"  // a workspace id: the same in every launch
    let env = ProcessInfo.processInfo.environment
    let phase = env["DEW_ENGINEUPGRADE_PHASE"] ?? "seed"
    let expect = env["DEW_ENGINEUPGRADE_EXPECT"] ?? "kept"  // kept | lost | observe
    let kept = expect == "kept"
    let after = env["DEW_ENGINEUPGRADE_AFTER"] == "1"
    // A read that answered: not nil, not the harness's "ERROR: …" for one that threw.
    func read(_ value: String?) -> String? { value.flatMap { $0.hasPrefix("ERROR:") ? nil : $0 } }
    let major = DewEngineBootstrap.chromiumMajorVersion
    func describe(_ l: [ExtensionInfo]) -> String { l.map { "\($0.id) en=\($0.isEnabled)" }.sorted().joined(separator: ", ") }
    if phase == "seed" {
      var probeID: String?
      do { probeID = try await ext.loadUnpacked(at: probeExtensionURL) } catch { notes.append("loadUnpacked error: \(error)") }
      let ct = harness.newTab(url: fixture("basic.html?upgrade=1"))
      _ = await waitLoaded(ct.handle)
      let shared = await eval(ct.handle, "(() => { document.cookie = 'upgshared=1; max-age=31536000; path=/'; return document.cookie; })()")
      ct.handle.close(force: true)
      check("engineupgrade-seed-shared", probeID != nil && shared?.contains("upgshared=1") == true,
            "engine \(major) probe=\(probeID ?? "nil") cookie=\(shared ?? "nil")")
      guard let probeID else { return }
      ext.isolatedProfileExtensions = { id in id == profileID ? [probeID] : [] }
      defer { ext.isolatedProfileExtensions = nil }
      let before = DewEngineBootstrap.isolatedExtensionSyncState(engine).count
      let t = harness.newTab(url: fixture("basic.html?upgrade=1"), profile: .isolated(id: profileID))
      _ = await waitLoaded(t.handle)
      let report = await waitIsolatedSync(after: before, profileID: profileID, timeout: 120)
      let iso = await eval(t.handle, "(() => { document.cookie = 'upgiso=1; max-age=31536000; path=/'; return document.cookie; })()")
      let list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID) ?? []
      check("engineupgrade-seed-isolated", list.contains { $0.id == probeID && $0.isEnabled } && iso?.contains("upgiso=1") == true,
            "isolated=[\(describe(list))] cookie=\(iso ?? "nil") report=\(report ?? [])")
      t.handle.close(force: true)
    } else {
      let ct = harness.newTab(url: fixture("basic.html?upgrade=1"))
      let sharedLoaded = await waitLoaded(ct.handle)
      let shared = sharedLoaded ? read(await eval(ct.handle, "document.cookie")) : nil
      if expect == "observe" {
        _ = await eval(ct.handle, "(() => { document.cookie = 'upgafter=1; max-age=31536000; path=/'; return document.cookie; })()")
      }
      ct.handle.close(force: true)
      await ext.refresh()
      let probe = ext.installed.first { $0.isUnpacked && $0.name.contains("Probe") }
      let t = harness.newTab(url: fixture("basic.html?upgrade=1"), profile: .isolated(id: profileID))
      let isoLoaded = await waitLoaded(t.handle)
      let iso = isoLoaded ? read(await eval(t.handle, "document.cookie")) : nil
      if expect == "observe" {
        _ = await eval(t.handle, "(() => { document.cookie = 'upgisoafter=1; max-age=31536000; path=/'; return document.cookie; })()")
      }
      let list = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profileID)
      t.handle.close(force: true)
      let isoProbe = list?.first { $0.isUnpacked && $0.name.contains("Probe") }
      // Readable at all; then kept (cookie and the probe on) or lost (no cookie, the probe off or gone); the cookies the
      // previous launch set must be there either way.
      let sharedRead = shared != nil, isoRead = iso != nil && list != nil
      let sharedKept = shared?.contains("upgshared=1") == true && probe?.isEnabled == true
      let sharedLost = shared?.contains("upgshared=1") == false && probe?.isEnabled != true
      let isoKept = iso?.contains("upgiso=1") == true && isoProbe?.isEnabled == true
      let isoLost = iso?.contains("upgiso=1") == false && isoProbe?.isEnabled != true
      let sharedAfter = !after || shared?.contains("upgafter=1") == true
      let isoAfter = !after || iso?.contains("upgisoafter=1") == true
      let sharedDetail = "engine \(major) loaded=\(sharedLoaded) cookie=\(shared ?? "unread") shared=[\(describe(ext.installed))]"
      let isoDetail = "engine \(major) loaded=\(isoLoaded) cookie=\(iso ?? "unread") isolated=\(list.map { "[\(describe($0))]" } ?? "unread")"
      if expect == "observe" {
        // What this engine did, for the script (the check's name says it); unreadable or half kept fails.
        let state = { (read: Bool, kept: Bool, lost: Bool) in !read ? "unread" : kept ? "kept" : lost ? "lost" : "partial" }
        let s1 = state(sharedRead, sharedKept, sharedLost), s2 = state(isoRead, isoKept, isoLost)
        check("engineupgrade-observed-shared-\(s1)", s1 == "kept" || s1 == "lost", sharedDetail)
        check("engineupgrade-observed-isolated-\(s2)", s2 == "kept" || s2 == "lost", isoDetail)
        await sleepSeconds(2)
        return
      }
      check(kept ? "engineupgrade-kept-shared" : "engineupgrade-lost-shared",
            sharedRead && (kept ? sharedKept : sharedLost) && sharedAfter, sharedDetail)
      check(kept ? "engineupgrade-kept-isolated" : "engineupgrade-lost-isolated",
            isoRead && (kept ? isoKept : isoLost) && isoAfter, isoDetail)
    }
    await sleepSeconds(2)
  }
}
