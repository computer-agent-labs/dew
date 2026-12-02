import AppKit
import DewCore
import GRDB

/// Brings SigmaOS's saved passwords into Dew: Touch ID, then the helper (`SigmaOSPasswordImporter`), then Dew's store
/// (`PasswordStore.importLogins(keepingSaved: true)`), then a summary. Two ways in:
/// - riding along with "Bring it over" (`DewBackend.importSigmaOSPasswords`), once per profile so a later bring-over
///   doesn't ask for Touch ID again; its summary is a toast, beside the data import's;
/// - the import sheet's SigmaOS source, on demand every time; its summary is a modal, like the CSV import's.
@MainActor
enum SigmaOSPasswordImportFlow {
  /// Riding along with "Bring it over": skipped once it has run on this profile.
  static func bringOverIfNeeded(app: AppState) async {
    guard !broughtOver(app) else { return }
    await run(app: app, presentation: .toast)
  }

  /// The import sheet's SigmaOS source: always runs, and shows its result in the sheet's modal layer.
  static func bringOverFromImportSheet(app: AppState, env: CommandEnvironment) async {
    await run(app: app, presentation: .modal(env))
  }

  private enum Presentation { case toast, modal(CommandEnvironment) }

  private static func run(app: AppState, presentation: Presentation) async {
    guard let passwords = app.passwords else { return }
    // Dev copies and automated runs must never read the Mac's real SigmaOS keychain: the same rule that keeps the
    // "Bring over your SigmaOS data?" offer out of them (`LaunchOptions.offersSigmaOSData`, i.e. `!isDevOrTestLaunch`),
    // so even an E2E, engine or mock-backend run of a production-signed build won't read it. Tests inject a result
    // through `SigmaOSPasswordImporter.testOverride`.
    guard SigmaOSPasswordImporter.testOverride != nil
            || (NSApp.delegate as? AppDelegate)?.options.isDevOrTestLaunch == false else { return }
    // One Touch ID sheet before the helper runs, the same gate Dew uses to reveal or export a password. Cancelling backs
    // out: nothing is read.
    guard await passwords.authenticate(reason: "bring your SigmaOS passwords into Dew") else { return }

    app.toasts.post(Toast(id: progressToastID, title: "Bringing over your SigmaOS passwords…", text: "", icon: "key.fill",
                          iconColorRole: .accent, sticky: true))
    let outcome = await SigmaOSPasswordImporter.bringOver()
    app.toasts.dismiss(id: progressToastID)

    if outcome.error != nil {
      // One plain line, no "helper" jargon; the one step that fixes it (design rule K27) is the summary's "Try again" button, not a
      // recital of the internal reason (`Outcome.error` still distinguishes a failure from "ran and found none").
      present(SigmaOSPasswordImport.Summary(title: "Couldn't bring over your SigmaOS passwords",
                                            text: "Dew couldn't read them from this Mac just now.", kind: .failure),
              app: app, presentation: presentation)
      return
    }

    var result = PasswordImportResult()
    if !outcome.rows.isEmpty { result = await passwords.importLogins(outcome.rows, keepingSaved: true) }
    // The helper read its group: don't ask again on the auto path (the import sheet still runs on demand).
    await markBroughtOver(app)
    present(SigmaOSPasswordImport.summary(found: outcome.found, saved: result.saved, kept: result.kept, failed: result.failed,
                                          reason: result.firstFailure), app: app, presentation: presentation)
  }

  private static func present(_ summary: SigmaOSPasswordImport.Summary, app: AppState, presentation: Presentation) {
    let (icon, role): (String, Toast.IconColorRole) = switch summary.kind {
    case .success: ("checkmark.circle.fill", .success)
    case .neutral: ("key", .accentAlt)
    case .failure: ("exclamationmark.triangle.fill", .failure)
    }
    let isFailure = summary.kind == .failure
    switch presentation {
    case .toast:
      // A failure toast carries the one step that fixes it (design rule K27): "Try again" re-runs the whole action.
      let retry: Toast.Action? = isFailure
        ? Toast.Action(title: "Try again", plain: true) { Task { @MainActor in await run(app: app, presentation: .toast) } }
        : nil
      app.toasts.post(Toast(title: summary.title, text: summary.text, icon: icon, iconColorRole: role, action: retry))
    case .modal(let env):
      let buttons: [ModalButton] = isFailure
        ? [ModalButton(title: "Try again", style: .mainAction) { Task { @MainActor in await run(app: app, presentation: .modal(env)) } },
           ModalButton(title: "Done", style: .cancelAction) {}]
        : [ModalButton(title: "Done", style: .mainAction) {}]
      env.modals.present(.sensitiveOperation(SensitiveOperation(
        title: summary.title, message: summary.text, icon: .symbol(icon), buttons: buttons)))
    }
  }

  // MARK: Marker

  private static let progressToastID = "sigmaos.passwords"

  /// This profile has brought SigmaOS's passwords over already (`AppStateKey.legacySigmaOSPasswordsMarker`).
  private static func broughtOver(_ app: AppState) -> Bool {
    (try? app.database.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.legacySigmaOSPasswordsMarker) }) != nil
  }

  private static func markBroughtOver(_ app: AppState) async {
    await LegacyImportService.markSigmaOSPasswordsBroughtOver(in: app.database)
  }
}
