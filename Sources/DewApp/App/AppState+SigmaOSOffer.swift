import GRDB
import DewCore

/// What this profile already has of SigmaOS on this Mac, for Settings › Account's "Bring over your SigmaOS data" row
/// (`SigmaOSOffer.hasSomethingToBringOver`). After setup it is never asked about: setup's import step is where it's
/// offered.
extension AppState {
  /// This profile has SigmaOS's local data: an earlier import recorded its store.
  var hasImportedSigmaOSData: Bool {
    (try? database.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.sigmaOSImportMarker) }) != nil
  }

  /// That import read SigmaOS's login stores too (`SigmaOSImportFlow.importCookies`).
  var hasImportedSigmaOSLogins: Bool {
    (try? database.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.sigmaOSLoginsMarker) }) != nil
  }
}
