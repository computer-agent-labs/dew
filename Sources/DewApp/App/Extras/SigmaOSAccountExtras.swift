import AppKit
import DewCore

extension AppExtras {
  static var sigmaOSAccount: (any SigmaOSAccountExtras)? { object as? any SigmaOSAccountExtras }
}

/// The account's half of "Bring it over" (`DewCoreExtras.bringOverSigmaOSProfile`), which Dew's own build adds.
/// Without it (nil), "Bring it over" brings SigmaOS's data on this Mac only.
@MainActor
protocol SigmaOSAccountExtras: AnyObject {
  /// A profile's backend is being wired (`AppDelegate.installBackend`). `automated`: a test run, which never reads the
  /// installed SigmaOS.
  func backendInstalled(_ backend: DewBackend, automated: Bool)
  /// The importer was made.
  func importerMade(_ importer: ImportSystem, app: AppState)
  /// The account was refreshed: just signed in, or a check-in.
  func accountRefreshed(_ backend: DewBackend, app: AppState)
}
