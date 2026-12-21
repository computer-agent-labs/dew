import WebKit
import XCTest
@testable import DewCore

/// What the CEF renderer evaluates for Dew's document-start user scripts in one frame (`Sources/Helper/helper_app.mm`,
/// `OnContextCreated`), for the DOM tests to inject the same way, one `WKUserScript` per evaluation: each shared prelude
/// once, on its own, right before the first script naming it, then each script's own source. A script in `broken` has
/// its own source replaced by a syntax error (a script that can't even start), the prelude untouched.
enum PageScriptInjection {
  struct Evaluation: Equatable {
    /// The script's name, or the prelude's (`dew-fields`).
    var name: String
    var source: String
  }

  static func evaluations(_ scripts: [UserScript], broken: Set<String> = []) -> [Evaluation] {
    var out: [Evaluation] = []
    var preludesRun: Set<String> = []
    for script in scripts {
      if let prelude = script.prelude, !preludesRun.contains(prelude.name) {
        preludesRun.insert(prelude.name)
        out.append(Evaluation(name: prelude.name, source: prelude.source))
      }
      out.append(Evaluation(name: script.name, source: broken.contains(script.name) ? "(function () { ( })();" : script.source))
    }
    return out
  }

  /// Stands in for Chromium patch 0026 in a WKWebView (docs/engine-cef-patches/pending/0026-COVERAGE.md): injected after
  /// the bridge shim and before the scripts, it sets `window.dew.nativeFormSignal = 1` as the CEF renderer does, and
  /// calls `__dewFields.engineWake()` as the engine would: one posted wake per frame for every batch of changes that
  /// adds or takes away a form, input or select (Blink's kAdd / kReassociate / kRemove), only once parsing has
  /// finished, and one after the page's own DOMContentLoaded handlers. Built on the browser's own MutationObserver
  /// (a test shim's counting wrapper keeps the native one as its prototype's constructor), so it isn't counted as the
  /// page's. Nothing reports a type change or a box shown: Blink doesn't either. `__engineWakesPosted` counts its wakes.
  static let nativeFormSignalStandIn = """
    (function () {
      var Native = window.MutationObserver.prototype.constructor, pending = false, parsed = false;
      window.dew.nativeFormSignal = 1;
      window.__engineWakesPosted = 0;
      function post() {
        if (pending) return;
        pending = true; window.__engineWakesPosted++;
        setTimeout(function () {
          pending = false;
          var f = window.__dewFields;
          if (f && typeof f.engineWake === 'function') f.engineWake();
        }, 0);
      }
      function formRelated(n) {
        return n.nodeType === 1 && (/^(FORM|INPUT|SELECT)$/.test(n.tagName) || !!(n.querySelector && n.querySelector('form,input,select')));
      }
      new Native(function (records) {
        if (!parsed) return;
        for (var i = 0; i < records.length; i++) {
          var r = records[i], k;
          for (k = 0; k < r.addedNodes.length; k++) if (formRelated(r.addedNodes[k])) return post();
          for (k = 0; k < r.removedNodes.length; k++) if (formRelated(r.removedNodes[k])) return post();
        }
      }).observe(document, { childList: true, subtree: true });
      document.addEventListener('DOMContentLoaded', function () { parsed = true; post(); });
    })();
    """

  /// Awaits a bounded timer inside the page using `callAsyncJavaScript` (avoiding `requestAnimationFrame`, which
  /// WebKit may suspend in a windowless `WKWebView`) so async observers, timers, and message posts flush before
  /// asserting absence.
  @MainActor static func drainPage(_ webView: WKWebView, ms: Int = 120) async throws {
    _ = try await webView.callAsyncJavaScript(
      "await new Promise(function (resolve) { setTimeout(function () { resolve(0); }, ms); }); return 0;",
      arguments: ["ms": ms],
      in: nil,
      contentWorld: .page
    )
  }
}

private struct MainActorJSValue: @unchecked Sendable {
  let value: Any?
}

@MainActor
private final class BoundedWait<T: Sendable> {
  private var continuation: CheckedContinuation<T, any Error>?
  private var timer: Task<Void, Never>?
  private var canceledBeforeAttach = false
  private let onFinish: (() -> Void)?

  init(onFinish: (() -> Void)? = nil) {
    self.onFinish = onFinish
  }

  var isPending: Bool { continuation != nil }

  func attach(_ continuation: CheckedContinuation<T, any Error>,
              timeout: TimeInterval,
              onTimeout: @escaping @MainActor () -> Result<T, any Error>) {
    if canceledBeforeAttach || Task.isCancelled {
      onFinish?()
      continuation.resume(throwing: CancellationError())
      return
    }
    self.continuation = continuation
    timer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(max(1, Int((timeout * 1000).rounded()))))
      guard let self, self.continuation != nil else { return }
      self.finish(onTimeout())
    }
  }

  func cancel() {
    canceledBeforeAttach = true
    finish(.failure(CancellationError()))
  }

  func finish(_ result: Result<T, any Error>) {
    timer?.cancel()
    timer = nil
    guard let cont = continuation else { return }
    continuation = nil
    onFinish?()
    cont.resume(with: result)
  }
}

@MainActor
private final class BoundedBoolWait {
  private var continuation: CheckedContinuation<Bool, Never>?
  private var timer: Task<Void, Never>?
  private var canceledBeforeAttach = false
  private let onFinish: (() -> Void)?

  init(onFinish: (() -> Void)? = nil) {
    self.onFinish = onFinish
  }

  func attach(_ continuation: CheckedContinuation<Bool, Never>,
              within: TimeInterval,
              onTimeout: @escaping @MainActor () -> Bool) {
    if canceledBeforeAttach || Task.isCancelled {
      onFinish?()
      continuation.resume(returning: onTimeout())
      return
    }
    self.continuation = continuation
    timer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(max(1, Int((within * 1000).rounded()))))
      guard let self, self.continuation != nil else { return }
      self.finish(onTimeout())
    }
  }

  func cancel(fallback: Bool) {
    canceledBeforeAttach = true
    finish(fallback)
  }

  func finish(_ value: Bool) {
    timer?.cancel()
    timer = nil
    guard let cont = continuation else { return }
    continuation = nil
    onFinish?()
    cont.resume(returning: value)
  }
}

/// Event-driven waiter queue for DOM test message recorders, eliminating 20 ms polling loops while keeping
/// bounded timeouts and exact absence windows.
@MainActor
final class DOMWaiters {
  private struct Entry {
    let id: UUID
    let predicate: () -> Bool
    let trigger: () -> Void
  }

  private var entries: [Entry] = []

  func notify() {
    guard !entries.isEmpty else { return }
    var remaining: [Entry] = []
    var ready: [Entry] = []
    for entry in entries {
      if entry.predicate() { ready.append(entry) }
      else { remaining.append(entry) }
    }
    entries = remaining
    for entry in ready { entry.trigger() }
  }

  func wait(timeout: TimeInterval = 5, describeTimeout: @escaping @MainActor () -> String,
            _ condition: @escaping @MainActor () -> Bool) async throws {
    try Task.checkCancellation()
    if condition() { return }
    let id = UUID()
    let state = BoundedWait<Void> { [weak self] in
      self?.entries.removeAll { $0.id == id }
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
        self.entries.append(Entry(id: id, predicate: condition, trigger: { state.finish(.success(())) }))
        state.attach(cont, timeout: timeout) {
          condition() ? .success(()) : .failure(DOMTestWebView.Timeout(description: describeTimeout()))
        }
      }
    } onCancel: {
      Task { @MainActor in state.cancel() }
    }
  }

  /// Resolves immediately as `true` once `condition()` holds, or returns `false` after `within` seconds.
  func waitBool(within: TimeInterval, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
    if condition() { return true }
    if Task.isCancelled { return false }
    let id = UUID()
    let state = BoundedBoolWait { [weak self] in
      self?.entries.removeAll { $0.id == id }
    }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
        self.entries.append(Entry(id: id, predicate: condition, trigger: { state.finish(true) }))
        state.attach(cont, within: within) { condition() }
      }
    } onCancel: {
      Task { @MainActor in state.cancel(fallback: false) }
    }
  }
}

/// Reusable, isolated `WKWebView` harness for the DOM page-script test suites.
///
/// Reuses the underlying `WKWebView` (and its WebContent process) across loads while keeping strict
/// cross-load isolation:
/// - Detaches the prior load's message receiver before navigation starts (dropping any `pagehide` or
///   in-flight messages from the previous document) and only activates the new load's receiver once
///   `didCommit` fires for the new `WKNavigation`.
/// - Uses a non-persistent `WKWebsiteDataStore` so nothing persists to disk or leaks storage.
/// - Reinstalls `WKUserScript`s whenever the script list changes and keeps them cached when identical.
/// - Replaces blind post-load sleeps with a deterministic readiness flush: awaits `didFinish` via
///   continuation, drains a `setTimeout(..., 0)` turn in the main frame and any same-origin subframes,
///   and awaits a sentinel message on the `dew` message channel so every message posted at
///   `DOMContentLoaded` or its 0 ms follow-up timers has already arrived.
/// - Discards (does not pool) any view that was attached to an `NSWindow` or whose WebContent process
///   terminated.
@MainActor
final class DOMTestWebView: NSObject, WKNavigationDelegate {
  struct Timeout: Error, CustomStringConvertible { var description: String }

  private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: DOMTestWebView?
    init(owner: DOMTestWebView) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      owner?.handleMessage(message)
    }
  }

  private static let flushMessageName = "__dewTestFlush"

  private static let readinessFlushBody = """
    var waitFrame = function (win, iframe) {
      return new Promise(function (resolve) {
        var done = false;
        var finish = function () {
          if (done) return;
          done = true;
          try {
            win.setTimeout(function () { resolve(0); }, 0);
          } catch (e) { resolve(0); }
        };
        try {
          var doc = win.document;
          var pendingSrcdoc = iframe && iframe.hasAttribute('srcdoc') && (!doc || doc.URL === 'about:blank');
          if (!pendingSrcdoc && doc && doc.readyState === 'complete') {
            finish();
          } else {
            if (iframe) iframe.addEventListener('load', finish, { once: true });
            win.addEventListener('load', finish, { once: true });
            window.setTimeout(finish, 500);
          }
        } catch (e) { finish(); }
      });
    };
    var waits = [waitFrame(window, null)];
    var frames = document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      try { if (frames[i].contentWindow) waits.push(waitFrame(frames[i].contentWindow, frames[i])); } catch (e) {}
    }
    await Promise.all(waits);
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dew) {
      window.webkit.messageHandlers.dew.postMessage({ name: '__dewTestFlush', token: flushToken });
    }
    return 0;
    """

  let webView: WKWebView
  private var installedSources: [String] = []
  private var activeNavigation: WKNavigation?
  private var loadWait: BoundedWait<Void>?
  private var activeReceiver: ((WKScriptMessage) -> Void)?
  private var pendingReceiver: ((WKScriptMessage) -> Void)?
  private var expectedFlushToken: String?
  private var flushArrived = false
  private var flushWait: BoundedWait<Void>?
  private var nextFlushSeq: UInt64 = 0
  private(set) var isHealthy = true
  private(set) var usedInWindow = false

  init(frame: CGRect) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    webView = WKWebView(frame: frame, configuration: configuration)
    super.init()
    configuration.userContentController.add(WeakMessageHandler(owner: self), name: "dew")
    webView.navigationDelegate = self
  }

  func hasInstalledSources(_ sources: [String]) -> Bool {
    !sources.isEmpty && installedSources == sources
  }

  func markUsedInWindow() {
    usedInWindow = true
  }

  func detachForPool() {
    if webView.superview != nil || webView.window != nil {
      usedInWindow = true
      webView.removeFromSuperview()
    }
    activeReceiver = nil
    pendingReceiver = nil
    activeNavigation = nil
    cancelPendingContinuations(with: CancellationError())
    if webView.isLoading { webView.stopLoading() }
  }

  func invalidate() {
    isHealthy = false
    detachForPool()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.configuration.userContentController.removeAllScriptMessageHandlers()
    webView.configuration.userContentController.removeAllUserScripts()
  }

  func load(html: String, baseURL: URL, frame: CGRect, sources: [String],
            timeout: TimeInterval = 5, receiver: @escaping (WKScriptMessage) -> Void) async throws {
    try Task.checkCancellation()
    if webView.superview != nil || webView.window != nil {
      usedInWindow = true
      webView.removeFromSuperview()
    }
    if webView.frame != frame { webView.frame = frame }
    activeReceiver = nil
    pendingReceiver = receiver
    cancelPendingContinuations(with: CancellationError())

    if sources != installedSources {
      let ucc = webView.configuration.userContentController
      ucc.removeAllUserScripts()
      for source in sources {
        ucc.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
      }
      installedSources = sources
    }

    let wait = BoundedWait<Void>()
    loadWait = wait
    defer { if loadWait === wait { loadWait = nil } }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
        wait.attach(cont, timeout: timeout) {
          .failure(Timeout(description: "timed out after \(timeout) s waiting for the page to load"))
        }
        guard wait.isPending else { return }
        self.activeNavigation = self.webView.loadHTMLString(html, baseURL: baseURL)
      }
    } onCancel: {
      Task { @MainActor in wait.cancel() }
    }

    try await flushReadiness(timeout: timeout)
  }

  /// Flushes `dew` script messages in-order without sleeping blindly.
  func flushMessages(in frame: WKFrameInfo? = nil, timeout: TimeInterval = 5) async throws {
    nextFlushSeq += 1
    let token = "f\(nextFlushSeq)"
    expectedFlushToken = token
    flushArrived = false
    _ = try await evalJS(
      "if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dew) { window.webkit.messageHandlers.dew.postMessage({ name: '__dewTestFlush', token: '\(token)' }); } 0",
      in: frame,
      timeout: timeout
    )
    if !flushArrived {
      try await waitForFlush(timeout: timeout)
    }
    expectedFlushToken = nil
  }

  private func flushReadiness(timeout: TimeInterval) async throws {
    nextFlushSeq += 1
    let token = "r\(nextFlushSeq)"
    expectedFlushToken = token
    flushArrived = false
    try await callAsyncJS(Self.readinessFlushBody, arguments: ["flushToken": token], timeout: timeout)
    if !flushArrived {
      try await waitForFlush(timeout: timeout)
    }
    expectedFlushToken = nil
  }

  private func waitForFlush(timeout: TimeInterval) async throws {
    if flushArrived { return }
    try Task.checkCancellation()
    let wait = BoundedWait<Void>()
    flushWait = wait
    defer { if flushWait === wait { flushWait = nil } }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
        if self.flushArrived {
          cont.resume()
          return
        }
        wait.attach(cont, timeout: timeout) {
          .failure(Timeout(description: "timed out after \(timeout) s waiting for page readiness flush"))
        }
      }
    } onCancel: {
      Task { @MainActor in wait.cancel() }
    }
  }

  private func callAsyncJS(_ body: String, arguments: [String: Any], timeout: TimeInterval) async throws {
    try Task.checkCancellation()
    let state = BoundedWait<Void>()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
        state.attach(cont, timeout: timeout) {
          .failure(Timeout(description: "timed out after \(timeout) s waiting for callAsyncJavaScript"))
        }
        guard state.isPending else { return }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
          switch result {
          case .success: state.finish(.success(()))
          case .failure(let error): state.finish(.failure(error))
          }
        }
      }
    } onCancel: {
      Task { @MainActor in state.cancel() }
    }
  }

  @discardableResult
  func evalJS(_ script: String, in frame: WKFrameInfo? = nil, timeout: TimeInterval = 5,
              describeTimeout: (@MainActor () -> String)? = nil) async throws -> Any? {
    try Task.checkCancellation()
    let state = BoundedWait<MainActorJSValue>()
    let box = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<MainActorJSValue, any Error>) in
        state.attach(cont, timeout: timeout) {
          let message = describeTimeout?() ?? "timed out after \(timeout) s waiting for evaluateJavaScript(\(script.prefix(80)))"
          return .failure(Timeout(description: message))
        }
        guard state.isPending else { return }
        if let frame {
          webView.evaluateJavaScript(script, in: frame, in: .page) { result in
            state.finish(result.map { MainActorJSValue(value: $0) })
          }
        } else {
          webView.evaluateJavaScript(script) { value, error in
            if let error { state.finish(.failure(error)) }
            else { state.finish(.success(MainActorJSValue(value: value))) }
          }
        }
      }
    } onCancel: {
      Task { @MainActor in state.cancel() }
    }
    return box.value
  }

  private func handleMessage(_ message: WKScriptMessage) {
    if let dict = message.body as? [String: Any],
       dict["name"] as? String == Self.flushMessageName,
       let token = dict["token"] as? String {
      if token == expectedFlushToken {
        flushArrived = true
        finishFlush(.success(()))
      }
      return
    }
    activeReceiver?(message)
  }

  private func finishLoad(_ result: Result<Void, any Error>) {
    let wait = loadWait
    loadWait = nil
    wait?.finish(result)
  }

  private func finishFlush(_ result: Result<Void, any Error>) {
    let wait = flushWait
    flushWait = nil
    wait?.finish(result)
  }

  private func cancelPendingContinuations(with error: any Error) {
    finishLoad(.failure(error))
    finishFlush(.failure(error))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard navigation == activeNavigation else { return }
    if let pending = pendingReceiver {
      activeReceiver = pending
      pendingReceiver = nil
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard navigation == activeNavigation else { return }
    if activeReceiver == nil, let pending = pendingReceiver {
      activeReceiver = pending
      pendingReceiver = nil
    }
    finishLoad(.success(()))
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    guard navigation == activeNavigation else { return }
    finishLoad(.failure(error))
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    guard navigation == activeNavigation else { return }
    finishLoad(.failure(error))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    isHealthy = false
    cancelPendingContinuations(with: Timeout(description: "WKWebView WebContent process terminated"))
  }
}

/// Bounded pool of reusable `DOMTestWebView`s with script-signature affinity.
@MainActor
final class DOMTestWebViewPool {
  private final class BundleCleanupObserver: NSObject, XCTestObservation {
    func testBundleDidFinish(_ testBundle: Bundle) {
      DOMTestWebViewPool.shared.drainFromClassTearDown()
    }
  }

  private static var cleanupObserver: BundleCleanupObserver?

  private static func ensureBundleCleanupRegistered() {
    guard cleanupObserver == nil else { return }
    let observer = BundleCleanupObserver()
    cleanupObserver = observer
    XCTestObservationCenter.shared.addTestObserver(observer)
  }

  /// Shared pool across the DOM page-script test classes so warm `WKWebView`s (and their WebContent processes)
  /// are reused across suites and drained once when the test bundle finishes.
  nonisolated static let shared = DOMTestWebViewPool(maxCount: 12)

  private var idle: [DOMTestWebView] = []
  private var totalCreated = 0
  private let maxCount: Int
  private var waiters: [CheckedContinuation<DOMTestWebView, Never>] = []

  nonisolated init(maxCount: Int = 6) {
    self.maxCount = max(1, maxCount)
  }

  func checkout(frame: CGRect, preferredSources: [String] = []) async -> DOMTestWebView {
    if self === Self.shared { Self.ensureBundleCleanupRegistered() }
    if !preferredSources.isEmpty, let index = idle.firstIndex(where: { $0.hasInstalledSources(preferredSources) }) {
      return idle.remove(at: index)
    }
    if !idle.isEmpty {
      return idle.removeLast()
    }
    if totalCreated < maxCount {
      totalCreated += 1
      return DOMTestWebView(frame: frame)
    }
    return await withCheckedContinuation { cont in
      waiters.append(cont)
    }
  }

  func checkin(_ view: DOMTestWebView) {
    view.detachForPool()
    let reusable = view.isHealthy && !view.usedInWindow
    if !reusable {
      view.invalidate()
      totalCreated = max(0, totalCreated - 1)
      if !waiters.isEmpty {
        let next = waiters.removeFirst()
        totalCreated += 1
        next.resume(returning: DOMTestWebView(frame: view.webView.frame))
      }
      return
    }
    if !waiters.isEmpty {
      let next = waiters.removeFirst()
      next.resume(returning: view)
    } else {
      idle.append(view)
    }
  }

  func withView<T>(frame: CGRect, preferredSources: [String] = [],
                   _ body: (DOMTestWebView) async throws -> T) async throws -> T {
    let view = await checkout(frame: frame, preferredSources: preferredSources)
    defer { checkin(view) }
    return try await body(view)
  }

  func drain() {
    for view in idle { view.invalidate() }
    idle.removeAll()
    totalCreated = 0
  }

  nonisolated func drainFromClassTearDown() {
    if Thread.isMainThread {
      MainActor.assumeIsolated { self.drain() }
    } else {
      DispatchQueue.main.sync { MainActor.assumeIsolated { self.drain() } }
    }
  }

  @MainActor
  private final class TaskBatch<Output: Sendable> {
    var tasks: [Task<Output, any Error>] = []
    var firstError: (any Error)?

    func recordFailure(_ error: any Error) {
      if firstError == nil { firstError = error }
      cancelAll()
    }

    func cancelAll() {
      for task in tasks { task.cancel() }
    }
  }

  /// Runs `body` concurrently on the main actor for every element of `items`, returning results in input order.
  /// On failure, cancels sibling tasks immediately and awaits their teardown before rethrowing.
  static func runConcurrently<Item: Sendable, Output: Sendable>(
    _ items: [Item],
    _ body: @escaping @MainActor @Sendable (Item) async throws -> Output
  ) async throws -> [Output] {
    let batch = TaskBatch<Output>()
    batch.tasks.reserveCapacity(items.count)
    for item in items {
      batch.tasks.append(Task { @MainActor in
        do {
          return try await body(item)
        } catch {
          batch.recordFailure(error)
          throw error
        }
      })
    }
    let tasks = batch.tasks
    return try await withTaskCancellationHandler {
      var results: [Output] = []
      results.reserveCapacity(items.count)
      do {
        for task in tasks {
          results.append(try await task.value)
        }
        return results
      } catch {
        batch.cancelAll()
        for task in tasks { _ = try? await task.value }
        throw batch.firstError ?? error
      }
    } onCancel: {
      Task { @MainActor in batch.cancelAll() }
    }
  }

  /// Runs independent `@MainActor` async scenarios concurrently, canceling and awaiting siblings if one throws.
  static func runScenarios(_ scenarios: [@MainActor @Sendable () async throws -> Void]) async throws {
    let batch = TaskBatch<Void>()
    batch.tasks.reserveCapacity(scenarios.count)
    for scenario in scenarios {
      batch.tasks.append(Task { @MainActor in
        do {
          try await scenario()
        } catch {
          batch.recordFailure(error)
          throw error
        }
      })
    }
    let tasks = batch.tasks
    try await withTaskCancellationHandler {
      do {
        for task in tasks {
          try await task.value
        }
      } catch {
        batch.cancelAll()
        for task in tasks { _ = try? await task.value }
        throw batch.firstError ?? error
      }
    } onCancel: {
      Task { @MainActor in batch.cancelAll() }
    }
  }
}

/// The two page scripts share the field detector as one prelude, which the engine evaluates once per frame for both
/// and each stays a script of its own: own name (the E2E's "the address script isn't
/// registered", `DEW_ENGINE_SKIP_SCRIPTS`), own message name, own source.
final class PageScriptPreludeTests: XCTestCase {
  func testBothScriptsNameTheDetectorAsTheirOnePrelude() {
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    XCTAssertEqual(passwords.prelude, FieldDetector.prelude)
    XCTAssertEqual(autofill.prelude, FieldDetector.prelude)
    XCTAssertEqual(FieldDetector.prelude.name, "dew-fields")
    XCTAssertEqual(FieldDetector.prelude.source, FieldDetector.source)
    XCTAssertEqual(passwords.name, "dew-passwords")
    XCTAssertEqual(autofill.name, "dew-autofill")
    XCTAssertEqual(PasswordsPageScript.messageName, "dew.passwords")
    XCTAssertEqual(AutofillPageScript.messageName, "dew.autofill")
    for script in [passwords, autofill] {
      XCTAssertEqual(script.injectionTime, .documentStart, script.name)
      XCTAssertTrue(script.allFrames, script.name)
      XCTAssertFalse(script.source.contains("var PATTERNS ="), "\(script.name)'s own source carries no detector copy")
    }
  }

  /// `source` stays one self-contained script (the detector, then the script) for engines that run one string each.
  func testEachScriptsSourceIsStillTheDetectorThenTheScript() {
    XCTAssertEqual(PasswordsPageScript.source, FieldDetector.source + ";\n" + PasswordsPageScript.userScript.source)
    XCTAssertEqual(AutofillPageScript.source, FieldDetector.source + ";\n" + AutofillPageScript.userScript.source)
    XCTAssertEqual(PasswordsPageScript.userScript(fieldsClick: .always).fullSource, FieldDetector.source + ";\n" + PasswordsPageScript.loginSource)
    XCTAssertEqual(AutofillPageScript.userScript(fieldsClick: .always).fullSource, FieldDetector.source + ";\n" + AutofillPageScript.script)
    XCTAssertEqual(PasswordsPageScript.userScript.fullSource, PasswordsPageScript.source)
    XCTAssertEqual(AutofillPageScript.userScript.fullSource, AutofillPageScript.source)
    XCTAssertEqual(UserScript(name: "plain", source: "1").fullSource, "1")
  }

  /// One detector evaluation per frame whichever runs first, and one with either script alone.
  func testTheDetectorIsEvaluatedOncePerFrame() {
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    for (scripts, names) in [([passwords, autofill], ["dew-fields", "dew-passwords", "dew-autofill"]),
                             ([autofill, passwords], ["dew-fields", "dew-autofill", "dew-passwords"]),
                             ([passwords], ["dew-fields", "dew-passwords"]),
                             ([autofill], ["dew-fields", "dew-autofill"])] {
      let evaluations = PageScriptInjection.evaluations(scripts)
      XCTAssertEqual(evaluations.map(\.name), names)
      XCTAssertEqual(evaluations.filter { $0.source.contains(FieldDetector.source) }.count, 1, "\(names)")
    }
    let before = 2 * FieldDetector.source.utf8.count + passwords.source.utf8.count + autofill.source.utf8.count
    let after = PageScriptInjection.evaluations([passwords, autofill]).reduce(0) { $0 + $1.source.utf8.count }
    XCTAssertEqual(before - after, FieldDetector.source.utf8.count, "a frame running both parses one detector less")
  }
}
