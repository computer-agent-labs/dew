import AppKit
import DewCore

/// Which mini-windows lie on the desktop picture because a video plays under them (`MiniWindowVideoGlass`): asked
/// again only when something it reads changed, on the next turn of the main loop, never per frame. A shown page's video
/// starting or stopping, or a page with one shown or hidden (`TabRuntime.shownVideoDidChange`); one of Dew's windows
/// moved, resized, moved display, covered or uncovered, closed, put in the Dock, in or out of full screen, or brought
/// forward; the Space; the backdrop; Reduce Transparency. Started by the first mini-window's background.
@MainActor
final class MiniWindowVideoGlassWatch {
  static let shared = MiniWindowVideoGlassWatch()

  /// The A/B switch, read once (`MiniWindowVideoGlass.optOutVariable`).
  private let environment = ProcessInfo.processInfo.environment.filter { $0.key == MiniWindowVideoGlass.optOutVariable }
  /// The runtimes that told of a shown video (weakly): the pages they show with one playing.
  private let runtimes = NSHashTable<TabRuntime>.weakObjects()
  /// Each mini-window's background, weakly, with its hold.
  private let backgrounds = NSMapTable<MiniWindowBackground, MiniWindowVideoGlass.Hold>.weakToStrongObjects()
  private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
  private var asked = false

  /// A mini-window's background in its window: watched from now on, and it lies on the picture at once if a video plays
  /// under it (a new root for a window already over one).
  func attach(_ background: MiniWindowBackground) {
    start()
    if backgrounds.object(forKey: background) == nil {
      let hold = MiniWindowVideoGlass.Hold()
      hold.onChange = { [weak background] on in background?.showsDesktopPicture = on }
      backgrounds.setObject(hold, forKey: background)
    }
    askSoon()
  }

  private var isEnabled: Bool {
    MiniWindowVideoGlass.isEnabled(environment: environment, ownGlass: MaxGlass.mode == .own,
                                   backdrop: MaxGlassBackdrop.shared.backdrop, drawsFlat: MaxGlass.drawsFlat, tests: MaxGlass.tests)
  }

  private func start() {
    guard tokens.isEmpty else { return }
    let center = NotificationCenter.default
    tokens.append((center, center.addObserver(forName: TabRuntime.shownVideoDidChange, object: nil, queue: .main) { [weak self] note in
      let runtime = note.object as? TabRuntime
      MainActor.assumeIsolated {
        if let runtime { self?.runtimes.add(runtime) }
        self?.askSoon()
      }
    }))
    let windowChanges: [Notification.Name] = [
      NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
      NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.willEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification, MaxGlassBackdrop.didChange,
    ]
    for name in windowChanges {
      tokens.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.askSoon() }
      }))
    }
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
      tokens.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.askSoon() }
      }))
    }
  }

  /// Once per turn of the main loop, however many windows moved in it: the window server has the new order by then.
  private func askSoon() {
    guard !asked else { return }
    asked = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.asked = false
        self.ask()
      }
    }
  }

  private func ask() {
    let enabled = isEnabled
    let videos = enabled ? videoWindows() : []
    for background in backgrounds.keyEnumerator().allObjects.compactMap({ $0 as? MiniWindowBackground }) {
      guard let hold = backgrounds.object(forKey: background) else { continue }
      // Nothing playing and nothing to turn off: no window is read (a drag of any of Dew's windows asks every turn).
      if videos.isEmpty, !hold.isOn { continue }
      guard let window = background.window as? MiniWindow, Self.isSeen(window) else {
        hold.update(wanted: false, immediately: true)
        continue
      }
      let fullScreen = window.styleMask.contains(.fullScreen)
      let wanted = enabled && MiniWindowVideoGlass.wantsPicture(mini: Self.surface(window), fullScreen: fullScreen, videos: videos)
      hold.update(wanted: wanted, immediately: !enabled || fullScreen)
    }
  }

  /// The windows showing a page with a video playing now, seen on this Space: Dew's browser windows and mini-windows.
  private func videoWindows() -> [MiniWindowVideoGlass.Surface] {
    var seen = Set<Int>()
    var surfaces: [MiniWindowVideoGlass.Surface] = []
    for runtime in runtimes.allObjects {
      for view in runtime.shownPlayingVideoViews {
        guard let window = view.window, !view.isHiddenOrHasHiddenAncestor, Self.isSeen(window),
              seen.insert(window.windowNumber).inserted else { continue }
        surfaces.append(Self.surface(window))
      }
    }
    return surfaces
  }

  /// On screen in this Space and not in the Dock (a background test run's windows are on a desktop of their own, never
  /// seen: open and out of the Dock is seen, as `MiniWindowController.noteOnScreen`).
  private static func isSeen(_ window: NSWindow) -> Bool {
    window.isVisible && !window.isMiniaturized
      && (TestLaunch.keepsOwnDesktop || (window.isOnActiveSpace && window.occlusionState.contains(.visible)))
  }

  private static func surface(_ window: NSWindow) -> MiniWindowVideoGlass.Surface {
    let screen = (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    return MiniWindowVideoGlass.Surface(frame: window.frame, screen: screen, number: window.windowNumber)
  }
}
