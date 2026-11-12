import AppKit
import DewCore
import Observation

/// What replaces SwiftUI's update loop in the twin: a view reads the state it shows
/// inside `read`; when any of it changes, `changed` runs once, later in the same run-loop turn, before AppKit lays out
/// and Core Animation commits (as SwiftUI's graph update does), with the animation the change was made under
/// (`TwinMotion.current` at the time of the change, the twin's transaction). Then it reads again.
@MainActor
final class TwinObservation {
  private let read: @MainActor () -> Void
  private let changed: @MainActor (Animation?) -> Void
  private var cancelled = false
  private var pending = false
  private var motion: Animation?
  /// The changing transaction's flags, while `changed` runs (`TwinMotion.flags` at the time of the change).
  private(set) var flags: TwinMotion.Flags = []

  /// Starts observing: `read` runs now (registering what it reads), `changed` doesn't.
  init(read: @escaping @MainActor () -> Void, changed: @escaping @MainActor (Animation?) -> Void) {
    self.read = read
    self.changed = changed
    track()
  }

  func cancel() { cancelled = true }

  private func track() {
    guard !cancelled else { return }
    withObservationTracking { read() } onChange: { [weak self] in
      // Called as the value is about to change, on the thread that changes it (the main thread for app state).
      MainActor.assumeIsolated {
        guard let self, !self.cancelled, !self.pending else { return }
        self.pending = true
        self.motion = TwinMotion.current
        self.flags = TwinMotion.flags
        TwinUpdateCycle.shared.enqueue { [weak self] in self?.fire() }
      }
    }
  }

  /// Runs a pending `changed` now, not at the turn's end: for a layout pass that comes first (a forced layout earlier in
  /// the same turn), so it lays out under the change's animation. Its queued run then does nothing.
  func fireNow() { fire() }

  private func fire() {
    guard pending, !cancelled else { return }
    pending = false
    let motion = self.motion
    self.motion = nil
    track()
    changed(motion)
    flags = []
  }
}

/// Runs the twin's pending view updates once per run-loop turn, just before the turn goes to sleep and before AppKit's
/// display cycle and Core Animation's commit (a `beforeWaiting` observer ordered ahead of both): changes made in one turn
/// reach the screen in the same frame, as SwiftUI's do.
@MainActor
final class TwinUpdateCycle {
  static let shared = TwinUpdateCycle()

  private var queue: [@MainActor () -> Void] = []
  private var observer: CFRunLoopObserver?

  private init() {
    // AppKit's display cycle (layout, display) and CA's commit observe beforeWaiting at orders ~1,999,000 / 2,000,000.
    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                  true, 1_000_000) { _, _ in
      MainActor.assumeIsolated { TwinUpdateCycle.shared.flush() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  func enqueue(_ update: @escaping @MainActor () -> Void) {
    queue.append(update)
  }

  /// Runs every pending update now (also those queued while flushing).
  func flush() {
    var rounds = 0
    while !queue.isEmpty, rounds < 8 {
      let batch = queue
      queue.removeAll()
      for update in batch { update() }
      rounds += 1
    }
  }
}
