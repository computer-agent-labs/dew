import AppKit
import Foundation

/// One unlock for Settings › Passwords & AutoFill's lists (saved passwords and cards), as Apple's Passwords app keeps
/// one: a Touch ID / password check in either tab opens both, and Settings closed and opened again, until
/// `idleLimit` passes with no activity in those lists, or until the Mac sleeps or its screen locks (`lock()`, called
/// from `observeSystemLocks`). Activity is the unlock itself and every click, key or scroll in the Settings window
/// while one of the two lists shows (`touch()`).
///
/// Only viewing the lists shares it: filling a login or card on a page, copying a password or card number, export and
/// Dew Agent's sign-ins still ask every time, so they never call it.
@MainActor
public final class ManagerUnlock {
  public static let idleLimit: TimeInterval = 5 * 60

  /// Runs `fire` once after a delay; the returned closure cancels it.
  public typealias Schedule = @MainActor (_ after: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void

  /// Unlocked and not yet expired by its timer (`isLive` also reads the clock).
  public private(set) var isUnlocked = false {
    didSet { if isUnlocked != oldValue { onChange(isUnlocked) } }
  }
  /// The lists show their lock again (or open) when this flips.
  public var onChange: (Bool) -> Void = { _ in }

  private let now: () -> Date
  private let schedule: Schedule
  private var lastActivity = Date.distantPast
  private var cancelTimer: (() -> Void)?
  /// The prompt in flight: a second tab asking meanwhile waits for it rather than prompting again.
  private var pending: Task<Bool, Never>?
  private let observers = Observers()

  public init(now: @escaping () -> Date = Date.init, schedule: @escaping Schedule = ManagerUnlock.timer) {
    self.now = now
    self.schedule = schedule
  }

  /// Unlocked and still inside `idleLimit` of the last activity.
  public var isLive: Bool { isUnlocked && now() < lastActivity.addingTimeInterval(Self.idleLimit) }

  /// Opens the lists: at once while the unlock is live (counted as activity), else after `authenticate`; a prompt
  /// already in flight is shared. False when the check failed or was cancelled.
  public func unlock(authenticate: @escaping @MainActor () async -> Bool) async -> Bool {
    if isLive {
      lastActivity = now()
      return true
    }
    if isUnlocked { lock() }  // past its limit before the timer fired
    if let pending { return await pending.value }
    let task = Task { @MainActor in await authenticate() }
    pending = task
    let ok = await task.value
    if pending == task { pending = nil }
    if ok, !isUnlocked {
      lastActivity = now()
      isUnlocked = true
      arm(after: Self.idleLimit)
    }
    return ok
  }

  /// Activity in an open list: the idle limit counts from now.
  public func touch() {
    guard isUnlocked else { return }
    guard isLive else { return lock() }
    lastActivity = now()
  }

  /// Locks at once (the Mac sleeps, its screen locks).
  public func lock() {
    cancelTimer?()
    cancelTimer = nil
    isUnlocked = false
  }

  /// Locks when the Mac or its displays go to sleep, the screen locks, or another user takes the session.
  /// `workspace` is `NSWorkspace.shared.notificationCenter`, `distributed` `DistributedNotificationCenter.default()`.
  public func observeSystemLocks(workspace: NotificationCenter, distributed: NotificationCenter) {
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                 NSWorkspace.sessionDidResignActiveNotification] {
      observers.list.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.lock() }
      }))
    }
    observers.list.append((distributed, distributed.addObserver(forName: Self.screenLocked, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.lock() }
    }))
  }

  public static let screenLocked = Notification.Name("com.apple.screenIsLocked")

  /// The timer checks at the limit and, after activity, again at the new one: one timer however busy the list is.
  private func arm(after delay: TimeInterval) {
    cancelTimer?()
    cancelTimer = schedule(max(delay, 0)) { [weak self] in
      guard let self, self.isUnlocked else { return }
      self.cancelTimer = nil
      let left = self.lastActivity.addingTimeInterval(Self.idleLimit).timeIntervalSince(self.now())
      if left <= 0 { self.lock() } else { self.arm(after: left) }
    }
  }

  /// The notification tokens, removed when the unlock goes.
  private final class Observers {
    var list: [(NotificationCenter, NSObjectProtocol)] = []
    deinit { for (center, token) in list { center.removeObserver(token) } }
  }

  /// A main-run-loop timer (common modes: it fires while a menu is open too).
  public static func timer(after: TimeInterval, fire: @escaping @MainActor () -> Void) -> () -> Void {
    let timer = Timer(timeInterval: after, repeats: false) { _ in MainActor.assumeIsolated { fire() } }
    timer.tolerance = 1
    RunLoop.main.add(timer, forMode: .common)
    return { timer.invalidate() }
  }
}
