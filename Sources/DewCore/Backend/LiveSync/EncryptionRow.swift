import Foundation

/// Settings › Account › Sync's "End-to-end encryption" row: what it says, and when it shows. Accounts start encrypted,
/// and the server alone switches one on (`seal` in its answers), so the row has nothing to press.
@MainActor
public enum EncryptionRow: Equatable {
  /// This Mac seals what it has (the key is made, `migrated` not sent yet).
  case encrypting
  case on

  nonisolated public static let title = "End-to-end encryption"

  public var subtitle: String {
    switch self {
    case .encrypting: "Encrypting…"
    case .on: "On. Only your Macs and iPhone can read what Dew syncs."
    }
  }

  /// The row, or nil when it isn't shown: the account is off, or not known yet.
  public static func row(_ live: LiveSyncService) -> EncryptionRow? {
    live.encrypting ? .encrypting : live.encryptionOn ? .on : nil
  }
}
