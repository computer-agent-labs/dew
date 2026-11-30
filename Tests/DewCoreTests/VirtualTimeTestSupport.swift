import Foundation

/// Virtual time for code that reads its clock and sleeps through injected closures (`DefaultBrowserWait.now`/`sleep`,
/// `TabRuntime.closedWindowNow`/`closedWindowSleep`): nothing wakes until the test moves the clock, so a test asserts at
/// exact instants and never waits in real time. Everything runs on the main actor, so between two moves every task the
/// code started runs until it sleeps again or ends.
@MainActor
final class VirtualTime {
  private(set) var now: Duration = .zero
  /// `finish()` ran: the test is over.
  private(set) var isFinished = false
  private var sleepers: [(at: Duration, resume: CheckedContinuation<Void, Never>)] = []

  nonisolated init() {}

  var seconds: Double { Double(now.components.seconds) + Double(now.components.attoseconds) / 1e18 }

  /// Sleeps until the clock has moved by `duration` (no wait for none). After `finish()` nobody would wake it, so it
  /// moves the clock on itself instead: a wait a test left going (a regression that never ends) still runs out its
  /// own time limits, rather than spinning on a frozen clock and hanging the whole run.
  func sleep(_ duration: Duration) async {
    guard duration > .zero else { return }
    if isFinished { now += duration; return }
    await withCheckedContinuation { sleepers.append((now + duration, $0)) }
  }

  /// Moves the clock on by `duration`, waking every sleeper due on the way at its own time.
  func advance(by duration: Duration) async {
    let target = now + duration
    while true {
      await drain()
      guard wakeNext(upTo: target) else { break }
    }
    now = target
    await drain()
  }

  /// Moves the clock from wake-up to wake-up until `done` (checked once the woken tasks have run), or until `limit` of
  /// virtual time has gone by, or nobody sleeps.
  func run(until done: () -> Bool, limit: Duration = .seconds(10)) async {
    while true {
      await drain()
      if done() || now >= limit || !wakeNext(upTo: limit) { return }
    }
  }

  /// Wakes every sleeper left (a call that never comes back), so no task outlives the test waiting.
  func finish() {
    isFinished = true
    let left = sleepers
    sleepers = []
    left.forEach { $0.resume.resume() }
  }

  /// Moves the clock to the next wake-up, if it's no later than `limit`, and wakes whoever is due then, in the order they
  /// went to sleep. False when nobody sleeps until then.
  private func wakeNext(upTo limit: Duration) -> Bool {
    guard let next = sleepers.map(\.at).min(), next <= limit else { return false }
    now = max(now, next)
    let due = sleepers.filter { $0.at <= now }
    sleepers.removeAll { $0.at <= now }
    due.forEach { $0.resume.resume() }
    return true
  }

  /// Lets the tasks that are ready run (they're all on the main actor) until each sleeps or ends. 20 yields is enough
  /// only while the code under test stays on the main actor: work on another executor could still be on its way after
  /// them.
  private func drain() async {
    for _ in 0..<20 { await Task.yield() }
  }
}
