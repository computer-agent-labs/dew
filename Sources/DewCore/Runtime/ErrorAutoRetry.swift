import Foundation
import os

/// Dew's error card retries a page that failed with a network error by itself, as
/// Chrome's error page does (`components/error_page/content/browser/net_error_auto_reloader.cc`):
/// - only a retryable network error (no connection, a time-out, a refused, reset or closed connection, a name not found,
///   the network changed) of an http(s) page that wasn't sent with POST;
/// - after Chrome's gaps (1 s, 5 s, 30 s, 1 min, 5 min, 10 min, 30 min), counted per failure: another error or another
///   address starts over. Chrome then goes on every 30 min; Dew stops after those seven (Try Again still works);
/// - only while the page is on screen with its card (the main window, a split screen), nothing is loading in it and the
///   Mac is online; a pause (hidden, offline, another navigation) starts the current gap over when it ends, as Chrome's;
/// - at once when the Mac's connection comes back (`setOnline`), for every page on screen, a mini-window's too (there a
///   Chromium page shows Chromium's own error page, which does the timed retries, as its own retry does: its gap would
///   wait; a WebKit page has none, so Dew's card shows and retries there as in a pane, `showsInMiniWindow`);
/// - through `BrowserHandle.retryFailedLoad`, which keeps the error: the card, the page's pill and the top bar stay as
///   they are until a retry commits (the card goes then) or fails again. No spinner, no flashing card.
@MainActor
public final class ErrorAutoRetry {
  /// Chrome's `GetNextReloadDelay`.
  public static let delays: [Duration] = [.seconds(1), .seconds(5), .seconds(30), .seconds(60), .seconds(300), .seconds(600), .seconds(1800)]
  /// A try that never started loading is given up after this (the engine dropped it), so the next one can come.
  public static let startTimeout: Duration = .seconds(10)

  /// Chromium net errors a retry can fix (`net_error_list.h`).
  public static let retryableCodes: Set<Int> = [
    -106,  // ERR_INTERNET_DISCONNECTED
    -21,   // ERR_NETWORK_CHANGED
    -7,    // ERR_TIMED_OUT
    -118,  // ERR_CONNECTION_TIMED_OUT
    -102,  // ERR_CONNECTION_REFUSED
    -101,  // ERR_CONNECTION_RESET
    -100,  // ERR_CONNECTION_CLOSED
    -104,  // ERR_CONNECTION_FAILED
    -109,  // ERR_ADDRESS_UNREACHABLE
    -105,  // ERR_NAME_NOT_RESOLVED
    -137,  // ERR_NAME_RESOLUTION_FAILED (no DNS while offline)
  ]

  /// The error card retries this failure by itself.
  public static func retries(_ error: LoadError) -> Bool {
    guard retryableCodes.contains(error.code), !error.isPost else { return false }
    let scheme = error.failedURL?.scheme?.lowercased()
    return scheme == "http" || scheme == "https"
  }

  /// A page as the retry sees it.
  public struct Page: Equatable, Sendable {
    /// The load error it shows (`TabLiveState.loadState`).
    public var error: LoadError?
    /// Something is loading in it (a retry, another navigation): no try meanwhile.
    public var busy: Bool
    /// On screen (`TabRuntime.visibleTabIDs`: the main window, a split screen, a mini-window).
    public var visible: Bool
    /// In a mini-window, where a Chromium page shows Chromium's own error page, which retries on its own timer.
    public var inMiniWindow: Bool
    /// Its engine: a WebKit page has no error page of its own, so Dew's card shows in a mini-window too and retries there.
    public var engine: PageEngine
    /// The engine's count of failed loads (`BrowserState.loadFailureCount`): one more than when a try went out means it
    /// failed, even when its loading was never seen (the engine coalesces its notifications).
    public var failures: Int

    public init(error: LoadError?, busy: Bool, visible: Bool, inMiniWindow: Bool, engine: PageEngine = .chromium,
                failures: Int = 0) {
      self.error = error
      self.busy = busy
      self.visible = visible
      self.inMiniWindow = inMiniWindow
      self.engine = engine
      self.failures = failures
    }

    /// Chromium's own error page shows and does the timed retries (a Chromium page in a mini-window): Dew's card doesn't.
    var enginePageRetries: Bool { inMiniWindow && engine == .chromium }
  }

  @MainActor private struct Entry {
    var code: Int
    var url: URL?
    /// Timed tries made for this failure.
    var tries = 0
    var timer: ScheduledWork?
    /// A try is out: waiting for it to start loading, then end (a failure; a commit clears the error and the entry).
    var trying = false
    var sawBusy = false
    /// `Page.failures` when the try went out.
    var failuresAtTry = 0
    var watchdog: ScheduledWork?

    init(_ error: LoadError) {
      code = error.code
      url = error.failedURL
    }

    func matches(_ error: LoadError) -> Bool { error.code == code && error.failedURL == url }

    mutating func cancel() {
      timer?.cancel(); timer = nil
      watchdog?.cancel(); watchdog = nil
    }
  }

  public var scheduler: any ShellScheduler
  private let page: @MainActor (UUID) -> Page?
  private let retry: @MainActor (UUID) -> Bool
  private var entries: [UUID: Entry] = [:]
  private let log = Logger(subsystem: "com.dewbrowser.macos", category: "error-retry")

  /// The Mac has a connection (`ConnectivityMonitor`); assumed until told otherwise.
  public private(set) var online = true
  /// Tries started (timed and on a connection coming back), for tests and diagnostics.
  public private(set) var triesStarted = 0

  /// - Parameters:
  ///   - page: the page now; nil once it's gone.
  ///   - retry: starts a try (`BrowserHandle.retryFailedLoad`); false if it couldn't.
  public init(scheduler: any ShellScheduler, page: @escaping @MainActor (UUID) -> Page?, retry: @escaping @MainActor (UUID) -> Bool) {
    self.scheduler = scheduler
    self.page = page
    self.retry = retry
  }

  /// The page has a failure being retried, or waiting to be.
  public func tracks(_ id: UUID) -> Bool { entries[id] != nil }

  /// The timed tries made for the page's current failure.
  public func tries(for id: UUID) -> Int { entries[id]?.tries ?? 0 }

  /// A try is due (the page's next gap is running).
  public func isScheduled(_ id: UUID) -> Bool { entries[id]?.timer != nil }

  /// The page changed (its load state, its pending navigation): starts, pauses or resumes its retries.
  public func refresh(_ id: UUID) { refresh(id, page: page(id)) }

  /// Same, with the page as the caller already knows it.
  public func refresh(_ id: UUID, page: Page?) {
    guard let page, let error = page.error, Self.retries(error) else {
      forget(id)
      return
    }
    if entries[id].map({ !$0.matches(error) }) ?? true {
      entries[id]?.cancel()
      entries[id] = Entry(error)   // a new failure: Chrome's count starts over
    }
    if page.busy {
      // Paused while something loads in the page (Chrome: while navigations are pending).
      entries[id]?.timer?.cancel()
      entries[id]?.timer = nil
      if entries[id]?.trying == true { entries[id]?.sawBusy = true }
      return
    }
    if let entry = entries[id], entry.trying, entry.sawBusy || page.failures > entry.failuresAtTry {
      endTry(id)  // the try failed (its loading seen, or only its failure)
    }
    guard let entry = entries[id], !entry.trying else { return }
    let canTry = page.visible && !page.enginePageRetries && online && entry.tries < Self.delays.count
    if canTry, entry.timer == nil {
      entries[id]?.timer = scheduler.schedule(after: Self.delays[entry.tries]) { [weak self] in self?.timerFired(id) }
    } else if !canTry, entry.timer != nil {
      entries[id]?.timer?.cancel()
      entries[id]?.timer = nil
    }
  }

  /// Visibility or the connection changed: every page's retries.
  public func refreshAll() {
    for id in Array(entries.keys) { refresh(id) }
  }

  /// The page's browser is gone (closed, unloaded): nothing to retry.
  public func forget(_ id: UUID) {
    entries[id]?.cancel()
    entries[id] = nil
  }

  /// The Mac's connection (`ConnectivityMonitor`). Offline pauses the timed tries; coming back tries every page on
  /// screen at once (not counted against Chrome's seven), and their gaps go on after a failure.
  public func setOnline(_ online: Bool) {
    let cameBack = online && !self.online
    self.online = online
    guard cameBack else {
      refreshAll()
      return
    }
    for id in Array(entries.keys) {
      guard let page = page(id), let error = page.error, entries[id]?.matches(error) == true, !page.busy, page.visible,
            entries[id]?.trying == false else {
        refresh(id)
        continue
      }
      entries[id]?.timer?.cancel()
      entries[id]?.timer = nil
      log.info("connection back: retrying a page now (error \(error.code, privacy: .public))")
      start(id, failures: page.failures)
    }
  }

  /// Something says the page's server is back (a local page's port answers, `ErrorPageView`): its try goes now, as when
  /// the connection comes back. Nothing while one is under way, or for a page not on screen. True when a try started.
  @discardableResult
  public func retryNow(_ id: UUID) -> Bool {
    guard let page = page(id), let error = page.error, entries[id]?.matches(error) == true, !page.busy, page.visible,
          !page.enginePageRetries, online, entries[id]?.trying == false else { return false }
    entries[id]?.timer?.cancel()
    entries[id]?.timer = nil
    log.info("server back: retrying a page now (error \(error.code, privacy: .public))")
    start(id, failures: page.failures)
    return true
  }

  // MARK: Tries

  private func timerFired(_ id: UUID) {
    guard entries[id] != nil else { return }
    entries[id]?.timer = nil
    guard let page = page(id), let error = page.error, entries[id]?.matches(error) == true, !page.busy, page.visible,
          !page.enginePageRetries, online else {
      refresh(id)
      return
    }
    entries[id]?.tries += 1
    log.info("retrying a page, try \(self.entries[id]?.tries ?? 0, privacy: .public) (error \(error.code, privacy: .public))")
    start(id, failures: page.failures)
  }

  /// Sends a try. The engine's notifications (`refresh`) may come back before `retry` returns.
  private func start(_ id: UUID, failures: Int) {
    entries[id]?.trying = true
    entries[id]?.sawBusy = false
    entries[id]?.failuresAtTry = failures
    entries[id]?.watchdog?.cancel()
    entries[id]?.watchdog = scheduler.schedule(after: Self.startTimeout) { [weak self] in
      guard let self, self.entries[id]?.trying == true, self.entries[id]?.sawBusy == false else { return }
      self.endTry(id)  // it never started loading
      self.refresh(id)
    }
    triesStarted += 1
    if !retry(id) {
      endTry(id)
      refresh(id)
    }
  }

  private func endTry(_ id: UUID) {
    entries[id]?.trying = false
    entries[id]?.sawBusy = false
    entries[id]?.watchdog?.cancel()
    entries[id]?.watchdog = nil
  }
}
