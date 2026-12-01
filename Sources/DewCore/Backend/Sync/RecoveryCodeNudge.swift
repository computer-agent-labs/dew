import Foundation

/// The nudge to make a recovery code: a card under
/// the pages once this Mac has the account's key (confirmed by the server) and the account has no code saved for it;
/// again 14 days after a Not now; never after two. Settings › Account › Sync keeps its row whatever the nudge does.
/// Counted per account (`live.syncedAccountID`).
@MainActor
public enum RecoveryCodeNudge {
  static let dismissals = "sync.recoveryNudge.dismissals"
  static let lastDismissed = "sync.recoveryNudge.lastDismissed"
  public static let againAfter: TimeInterval = 14 * 86_400

  public static func shows(live: LiveSyncService?, defaults: UserDefaults, now: Date = Date()) -> Bool {
    guard let live, live.isActive, live.canMakeRecoveryCode, live.recoveryMade == nil, !live.recoverySaving,
          let account = live.syncedAccountID else { return false }
    switch defaults.integer(forKey: key(dismissals, account)) {
    case 0: return true
    case 1: return now.timeIntervalSince1970 - defaults.double(forKey: key(lastDismissed, account)) >= againAfter
    default: return false
    }
  }

  /// Not now.
  public static func notNow(live: LiveSyncService?, defaults: UserDefaults, now: Date = Date()) {
    guard let account = live?.syncedAccountID else { return }
    defaults.set(defaults.integer(forKey: key(dismissals, account)) + 1, forKey: key(dismissals, account))
    defaults.set(now.timeIntervalSince1970, forKey: key(lastDismissed, account))
  }

  static func key(_ name: String, _ account: UUID) -> String { "\(name).\(account.uuidString)" }

  /// Forgets the account's Not nows (tests).
  public static func forget(live: LiveSyncService?, defaults: UserDefaults) {
    guard let account = live?.syncedAccountID else { return }
    for name in [dismissals, lastDismissed] { defaults.removeObject(forKey: key(name, account)) }
  }
}

/// Settings › Account › Sync's "Recovery code" row, once the account's history is sealed: what it says, and
/// its button, which opens the recovery code page.
public enum RecoveryCodeRow {
  public static let title = "Recovery code"

  @MainActor
  public static func texts(_ live: LiveSyncService) -> (subtitle: String, button: String) {
    if live.needsHistoryKey { return ("Type it to read your synced data on this Mac.", "Enter code") }
    if live.recoverySaving { return ("Saving. It's kept once Dew's server has it, as soon as you're online.", "Open") }
    if let made = live.recoveryMade {
      return ("Made \(made.formatted(date: .abbreviated, time: .omitted)). The way back in if you lose every Mac.", "Make a new one")
    }
    return ("Not made yet. The way back in to your synced data if you lose every Mac.", "Make one")
  }
}
