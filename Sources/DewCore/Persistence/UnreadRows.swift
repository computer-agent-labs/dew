import Foundation

/// Records that `SessionStore` could not read (or only read partly) while loading a database.
/// Kept so live sync parks them in `LiveSyncState.unapplied` instead of treating their absence as local deletes.
public struct UnreadRows: Sendable, Equatable {
  /// Synced records whose row could not be decoded, when their canonical id was still readable.
  public var rows: Set<LiveRecordKey> = []
  /// Synced collections where a row's own id could not be read (any missing account row in that collection waits).
  public var collections: Set<String> = []
  /// Synced records that loaded in memory with one or more fields dropped or defaulted.
  public var partly: [LiveRecordKey: Set<String>] = [:]
  /// Private workspace ids whose row could not be decoded (kept out of sync, never deleted or turned public).
  public var privateWorkspaces: Set<String> = []
  /// `SettingKey.retiredAgentThreads` failed to decode; hydrated from live sync's `agentretired` rows before diffing.
  public var retiredAgentThreadsUnread = false
  /// Database table names that had unreadable or invalid-id rows on load (used to keep tidy-up and full-table
  /// rewrites from wiping unreadable rows on disk).
  public var tables: Set<String> = []

  public init() {}

  public var isEmpty: Bool {
    rows.isEmpty && collections.isEmpty && partly.isEmpty && privateWorkspaces.isEmpty && !retiredAgentThreadsUnread
  }

  public mutating func markPartly(_ key: LiveRecordKey, _ field: String) {
    partly[key, default: []].insert(field)
  }

  public mutating func formUnion(_ other: UnreadRows) {
    rows.formUnion(other.rows)
    collections.formUnion(other.collections)
    for (k, fields) in other.partly { partly[k, default: []].formUnion(fields) }
    privateWorkspaces.formUnion(other.privateWorkspaces)
    retiredAgentThreadsUnread = retiredAgentThreadsUnread || other.retiredAgentThreadsUnread
    tables.formUnion(other.tables)
  }
}
