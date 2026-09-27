import Foundation

/// Tokenised history titles/hosts and history-derived indexes kept across Lazy Search presentations.
/// Opening the bar then only redoes work for what changed: entries whose
/// title changed are re-tokenised, and the O(history) derived lists are rebuilt only when the history array itself
/// changed (see `ArrayIdentity`).
@MainActor
public final class LazySearchIndexCache {
  public struct Cached: Sendable {
    public let title: String
    public let tokens: LazySearchRanking.CandidateTokens
  }

  public private(set) var table: [UUID: Cached] = [:]

  public init() {}

  private var domainCache: (fingerprint: Int, domains: [String])?

  /// Ranked autocomplete domains, recomputed when the history's size/scores change or at most hourly (time decay).
  public func rankedDomains(_ entries: [HistoryEntry], now: Date) -> [String] {
    let fingerprint = Self.domainFingerprint(entries, now: now)
    if let domainCache, domainCache.fingerprint == fingerprint { return domainCache.domains }
    let domains = Self.rankDomains(entries, now: now)
    domainCache = (fingerprint, domains)
    return domains
  }

  private nonisolated static func domainFingerprint(_ entries: [HistoryEntry], now: Date) -> Int {
    var fingerprint = entries.count &* 31 &+ Int(now.timeIntervalSince1970 / 3600)
    for entry in entries { fingerprint = fingerprint &* 31 &+ Int(entry.visitScore) }
    return fingerprint
  }

  private nonisolated static func rankDomains(_ entries: [HistoryEntry], now: Date) -> [String] {
    LazySearchRanking.rankDomains(history: LazySearchRanking.domainInputs(from: entries), defaults: LazySearchRanking.defaultDomains, now: now)
  }

  /// History array whose entries all have current tokens in `table` (skips the O(n) title check when unchanged).
  private var tokenisedHistory = ArrayIdentity<HistoryEntry>()

  /// Tokenises missing / retitled entries synchronously.
  public func update(_ entries: [HistoryEntry]) {
    guard !tokenisedHistory.matches(entries) else { return }
    for entry in entries {
      let title = entry.displayTitle
      if table[entry.id]?.title != title {
        table[entry.id] = Cached(title: title, tokens: LazySearchRanking.CandidateTokens(title: title, url: entry.url))
      }
    }
    tokenisedHistory = ArrayIdentity(entries)
  }

  /// Tokenises missing entries off the main actor (call after launch / when history grows), then merges.
  public func prewarm(_ entries: [HistoryEntry]) async {
    let pending = entries.filter { table[$0.id]?.title != $0.displayTitle }.map { ($0.id, $0.displayTitle, $0.url) }
    guard !pending.isEmpty else { return }
    let computed = await Task.detached(priority: .utility) {
      pending.map { ($0.0, Cached(title: $0.1, tokens: LazySearchRanking.CandidateTokens(title: $0.1, url: $0.2))) }
    }.value
    for (id, cached) in computed where table[id]?.title != cached.title { table[id] = cached }
  }

  /// Builds everything a presentation derives from `history` (tokens, ranked domains, positions, candidates) off the main
  /// actor, so the next Lazy Search finds it cached. Call after history loads / large imports / E2E seeding; `history`
  /// is the list `LazySearchSnapshot.capture` will read (`history(_:merging:)`, sorted).
  public func prewarmIndexes(history: [HistoryEntry], pendingTabIDs: Set<UUID>, now: Date) async {
    await prewarm(history)
    update(history)
    let tokens = table
    let built = await Task.detached(priority: .utility) {
      (fingerprint: Self.domainFingerprint(history, now: now), domains: Self.rankDomains(history, now: now),
       positions: LazySearchSnapshot.HistoryPositions(history: history),
       candidates: LazySearchSnapshot.HistoryCandidates(history: history, pendingTabIDs: pendingTabIDs, historyTokens: tokens))
    }.value
    domainCache = (built.fingerprint, built.domains)
    positions = built.positions
    positionsHistory = ArrayIdentity(history)
    candidates = built.candidates
    candidatesKey = (ArrayIdentity(history), pendingTabIDs)
  }

  // MARK: - Merged history (app history + E2E synthetic rows)

  private var mergeInputs = (real: ArrayIdentity<HistoryEntry>(), extra: ArrayIdentity<HistoryEntry>())
  private var merged: [HistoryEntry] = []

  /// `real + extra` ordered by `visitScore` descending exactly like a stable sort of the concatenation (ties keep
  /// `real` first, then input order); cached while both inputs are unchanged.
  public func history(_ real: [HistoryEntry], merging extra: [HistoryEntry]) -> [HistoryEntry] {
    guard !extra.isEmpty else { return real }
    if mergeInputs.real.matches(real), mergeInputs.extra.matches(extra) { return merged }
    merged = LazySearchRanking.stableMergedByScore(real, extra)
    mergeInputs = (ArrayIdentity(real), ArrayIdentity(extra))
    return merged
  }

  // MARK: - History-derived lists

  private var candidatesKey = (history: ArrayIdentity<HistoryEntry>(), pending: Set<UUID>())
  private var candidates: LazySearchSnapshot.HistoryCandidates?

  /// The snapshot's history candidates (pages that aren't open), cached while the history array and the
  /// pending-deletion tabs are unchanged. Uses the tokens in `table` (run `update(_:)` for `history` first).
  public func historyCandidates(_ history: [HistoryEntry], pendingTabIDs: Set<UUID>) -> LazySearchSnapshot.HistoryCandidates {
    if let candidates, candidatesKey.history.matches(history), candidatesKey.pending == pendingTabIDs { return candidates }
    let built = LazySearchSnapshot.HistoryCandidates(history: history, pendingTabIDs: pendingTabIDs, historyTokens: table)
    candidates = built
    candidatesKey = (ArrayIdentity(history), pendingTabIDs)
    return built
  }

  /// Tokens of the last presentation's tab candidates and command rows (only those are kept).
  var tabTokens: [UUID: LazySearchSnapshot.TabTokens] = [:]
  var commandRows: [CommandID: LazySearchSnapshot.CommandRowSnapshot] = [:]

  private var positionsHistory = ArrayIdentity<HistoryEntry>()
  private var positions: LazySearchSnapshot.HistoryPositions?

  /// Position of every history id (last occurrence) and URL (first occurrence), cached per history array.
  public func historyPositions(_ history: [HistoryEntry]) -> LazySearchSnapshot.HistoryPositions {
    if let positions, positionsHistory.matches(history) { return positions }
    let built = LazySearchSnapshot.HistoryPositions(history: history)
    positions = built
    positionsHistory = ArrayIdentity(history)
    return built
  }
}

/// Identity of an array's storage, for "is this still the same array?" checks in O(1).
///
/// It keeps the array it was made from, so that storage can neither be freed and reused nor mutated in place (a
/// mutation by another owner copies it first): while this value lives, sharing storage means equal contents.
struct ArrayIdentity<Element> {
  private var array: [Element]?

  init() { array = nil }
  init(_ array: [Element]) { self.array = array }

  func matches(_ other: [Element]) -> Bool {
    guard let array, array.count == other.count else { return false }
    return array.withUnsafeBufferPointer { a in other.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
  }
}
