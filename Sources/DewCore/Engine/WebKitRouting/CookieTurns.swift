import Foundation

/// One job at a time reads or writes a profile's cookie stores, so none sees a site another is halfway through writing:
/// live sync's writes of another Mac's sets (a turn for each wave of whole sites), its cookie check's reads, and the
/// checks that keep a site's cookies level between Chromium and WebKit. A page's load is served before waiting
/// background jobs. A turn ends when its holder gives it up, or once `lease` passed (a store that never answers holds
/// nobody up for longer): its holder then finds `isHeld` false, and writes and marks nothing more.
@MainActor
public final class CookieTurns {
  /// Who waits: a page's load goes before every background job waiting.
  public enum Kind: Sendable { case load, background }

  /// A turn taken. Hold it only while reading or writing the stores.
  @MainActor
  public final class Turn {
    fileprivate weak var turns: CookieTurns?
    fileprivate let profile: ProfileKind
    fileprivate let id: Int
    fileprivate init(turns: CookieTurns, profile: ProfileKind, id: Int) {
      self.turns = turns
      self.profile = profile
      self.id = id
    }
    /// Still this holder's: neither given up nor past its lease.
    public var isHeld: Bool { turns?.holders[profile]?.id == id }
    public func give() { turns?.end(profile, id) }
  }

  /// How long a turn lasts at most.
  public var lease: Duration = .seconds(10)
  /// Waits out a lease (a test's virtual clock).
  var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  /// Called when a lease ran out (logged by the app).
  public var leaseRanOut: (@MainActor () -> Void)?

  private var holders: [ProfileKind: (id: Int, lease: Task<Void, Never>)] = [:]
  private var waiting: [ProfileKind: [(kind: Kind, id: Int, granted: CheckedContinuation<Void, Never>)]] = [:]
  private var taken = 0

  public init() {}

  /// The profile's turn, once the jobs ahead gave it up (or their leases ran out).
  public func take(_ profile: ProfileKind, _ kind: Kind = .background) async -> Turn {
    taken += 1
    let turn = Turn(turns: self, profile: profile, id: taken)
    if holders[profile] == nil {
      grant(profile, turn.id)
    } else {
      await withCheckedContinuation { waiting[profile, default: []].append((kind, turn.id, $0)) }
    }
    return turn
  }

  private func grant(_ profile: ProfileKind, _ id: Int) {
    let lease = lease, sleep = sleep
    holders[profile] = (id, Task { @MainActor [weak self] in
      await sleep(lease)
      guard !Task.isCancelled, let self, self.holders[profile]?.id == id else { return }
      self.leaseRanOut?()
      self.end(profile, id)
    })
  }

  private func end(_ profile: ProfileKind, _ id: Int) {
    guard let holder = holders[profile], holder.id == id else { return }
    holder.lease.cancel()
    holders[profile] = nil
    guard var queue = waiting[profile], !queue.isEmpty else { return }
    let next = queue.remove(at: queue.firstIndex { $0.kind == .load } ?? 0)
    waiting[profile] = queue.isEmpty ? nil : queue
    grant(profile, next.id)
    next.granted.resume()
  }

  /// Runs `work`, returning when it ends or once `budget` passed, whichever is first (the work goes on unwaited): true
  /// when it ended in time.
  @discardableResult
  public static func run(within budget: Duration, sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                         _ work: @escaping @MainActor () async -> Void) async -> Bool {
    final class Once { var resumed = false }
    let once = Once()
    return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
      @MainActor func end(_ inTime: Bool) { if !once.resumed { once.resumed = true; done.resume(returning: inTime) } }
      Task { @MainActor in await work(); end(true) }
      Task { @MainActor in await sleep(budget); end(false) }
    }
  }
}
