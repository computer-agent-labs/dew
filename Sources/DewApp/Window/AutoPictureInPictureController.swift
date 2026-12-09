import AppKit
import DewCore
import Observation

/// Automatic Picture in Picture (Settings › Pages & Links), for every window: which pages are on screen, which of them
/// were left in a way that counts, and the pages' answers, given to `AutoPictureInPicture`, whose actions it carries out.
///
/// On screen: in a main window's panes or its full-screen windows, or in a mini-window, while that window isn't
/// minimised. A page leaves when a main window that showed it stops showing it and is still open (another page or
/// workspace there, the window minimised), or when its mini-window is minimised. Pages that go off screen with their
/// window closing, a mini-window ending, or behind the sign-in card or setup don't float; nor after quit or an account
/// switch (`stop`). Dew hidden (⌘H) isn't leaving: Chromium's floating window is Dew's own and would hide with it, shown
/// only when Dew is, as the page comes back (and closed then).
@MainActor
final class AutoPictureInPictureController {
  private unowned let services: AppServices
  private var rule = AutoPictureInPicture()
  /// Each page on screen, and where: leaving it counts while that main window stays open, or while that mini-window is
  /// minimised (not closed).
  private var shownIn: [UUID: Place] = [:]
  /// Each page waiting to float, and where it left: closed (or out of the Dock) meanwhile, it doesn't.
  private var leftFrom: [UUID: Place] = [:]
  /// Pages Dew put in Picture in Picture whose window has been seen open: one closed after that is no longer Dew's.
  private var seenFloating: Set<UUID> = []
  private var wake: Task<Void, Never>?
  private var observers: [any NSObjectProtocol] = []
  private var stopped = false
  /// Floats anything at all. Not in E2E runs (`DEW_E2E_AUTO_PIP=1`, or a test that sets it, turns it on): their pages
  /// left playing would float a window over every desktop, the person's included.
  var isArmed = !TestLaunch.isE2E() || ProcessInfo.processInfo.environment["DEW_E2E_AUTO_PIP"] == "1"
  /// Counts the watches on the floating pages: only the latest asks again.
  private var watchSerial = 0

  /// A main window or a page's mini-window, held weakly.
  private struct Place {
    weak var app: AppState?
    weak var miniWindow: NSWindow?
  }

  init(services: AppServices) {
    self.services = services
  }

  func start() {
    let runtime = services.runtime
    let previous = runtime.onVisibleTabsChanged
    runtime.onVisibleTabsChanged = { [weak self] tabs in
      previous?(tabs)
      self?.refresh()
    }
    let center = NotificationCenter.default
    for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      })
    }
  }

  /// Quitting or switching accounts: nothing more floats, and nothing Dew opened is followed.
  func stop() {
    stopped = true
    wake?.cancel()
    wake = nil
    rule.reset()
    shownIn = [:]
    leftFrom = [:]
    seenFloating = []
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
  }

  // MARK: Watching

  private func refresh() {
    guard !stopped else { return }
    let gated = services.requiresSignIn || services.onboarding != nil
    var onScreen: Set<UUID> = []
    var places: [UUID: Place] = [:]
    if !gated {
      for app in services.windows.open where !app.isClosed {
        guard let window = app.window, !window.isMiniaturized else { continue }
        for tab in app.windowVisibleTabs {
          onScreen.insert(tab.id)
          places[tab.id] = Place(app: app)
        }
      }
      let minis = services.miniWindows
      for tab in minis.tabs {
        guard let window = minis.window(for: tab.id), !window.isMiniaturized else { continue }
        onScreen.insert(tab.id)
        if places[tab.id] == nil { places[tab.id] = Place(miniWindow: window) }
      }
    }
    var left: Set<UUID> = []
    if !gated {
      for (id, from) in shownIn where !onScreen.contains(id) && stillLeft(id, from: from) {
        left.insert(id)
        leftFrom[id] = from
      }
    }
    shownIn = places
    for id in onScreen { leftFrom[id] = nil }
    carryOut(rule.update(onScreen: onScreen, left: left, at: Date()))
    schedule()
  }

  private func schedule() {
    wake?.cancel()
    wake = nil
    guard let due = rule.nextDue else { return }
    let delay = max(0.02, due.timeIntervalSinceNow)
    wake = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.fire()
    }
  }

  private func fire() {
    guard !stopped else { return }
    let runtime = services.runtime
    // Behind the sign-in card or setup, those due are dropped.
    let gated = services.requiresSignIn || services.onboarding != nil
    let actions = rule.takeDue(at: Date(), enabled: isArmed && !gated && services.preferences.automaticPictureInPicture,
                               anyPictureInPicture: !runtime.pictureInPictureTabIDs.isEmpty) { [self] id in page(id) }
    for case .enter(let id) in actions { leftFrom[id] = nil }
    carryOut(actions)
    schedule()
  }

  /// The page went off screen from `from` in a way that counts: its main window is still open, or its mini-window is
  /// still its own and minimised (a mini-window closed, by Done or otherwise, doesn't count).
  private func stillLeft(_ id: UUID, from: Place) -> Bool {
    if let app = from.app { return !app.isClosed && services.windows.open.contains { $0 === app } }
    guard let window = from.miniWindow else { return false }
    return services.miniWindows.window(for: id) === window && window.isMiniaturized
  }

  /// What the page does now, as the rule reads it; nil when it can't float at all (gone, freed, its window closed).
  private func page(_ id: UUID) -> AutoPictureInPicture.Page? {
    let runtime = services.runtime
    guard let tab = runtime.anyTab(withID: id), let browser = runtime.browser(for: tab) else { return nil }
    let live = tab.liveState
    guard live.hasBrowser, !live.isDiscarded, !live.isCrashed, !live.pendingDeletion else { return nil }
    if let from = leftFrom[id], !stillLeft(id, from: from) { return nil }
    if let workspace = tab.workspace {
      guard workspace.archivedTimestamp == nil, services.library.workspaces.contains(workspace) else { return nil }
    }
    let session = live.mediaSession
    let state = browser.state
    return AutoPictureInPicture.Page(
      id: id, isPlaying: session?.isPlaying == true, hasVideo: session?.hasVideo == true || live.hasVideo, isMuted: live.isMuted,
      isExcluded: tab.isPrivatePage || runtime.isPrivate(tab) || tab.workspace?.isAgents == true,
      usesCameraOrMicrophone: state.isCapturingCamera || state.isCapturingMicrophone,
      isFullscreen: live.isFullscreen || live.inFullscreenWindow, isInPictureInPicture: live.isInPictureInPicture,
      startedAt: live.mediaStartedAt)
  }

  private func carryOut(_ actions: [AutoPictureInPicture.Action]) {
    let runtime = services.runtime
    for action in actions {
      switch action {
      case .enter(let id):
        guard let browser = runtime.browser(forTabID: id) else {
          carryOut(rule.answered(id, entered: false))
          continue
        }
        browser.enterPictureInPictureAutomatically { [weak self] entered in
          guard let self, !self.stopped else { return }
          self.carryOut(self.rule.answered(id, entered: entered))
          self.watchFloating()
        }
      case .exit(let id):
        seenFloating.remove(id)
        runtime.browser(forTabID: id)?.exitPictureInPicture()
      }
    }
  }

  /// Follows the pages Dew put in Picture in Picture: once one's window has been seen open and then closes (its ✕, the
  /// player card, the page), it is no longer Dew's to close.
  private func watchFloating() {
    watchSerial &+= 1
    let serial = watchSerial
    let runtime = services.runtime
    let tabs = rule.opened.map { id in (id, runtime.anyTab(withID: id)) }
    for (id, tab) in tabs {
      guard let tab, tab.liveState.hasBrowser else {
        rule.ended(id)
        seenFloating.remove(id)
        continue
      }
      if tab.liveState.isInPictureInPicture {
        seenFloating.insert(id)
      } else if seenFloating.remove(id) != nil {
        rule.ended(id)
      }
    }
    let watched = tabs.compactMap(\.1)
    guard !rule.opened.isEmpty, !watched.isEmpty else { return }
    withObservationTracking {
      for tab in watched { _ = tab.liveState.isInPictureInPicture; _ = tab.liveState.hasBrowser }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, !self.stopped, self.watchSerial == serial else { return }
        self.watchFloating()
      }
    }
  }
}
