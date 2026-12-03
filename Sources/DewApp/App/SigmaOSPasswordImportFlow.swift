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
  /// The Touch ID / device-password reason shown before passwords come over: macOS reads ""Dew" is trying to <this>."
  /// An imperative verb phrase with no redundant "into Dew", matching the app's other password prompts ("export your
  /// saved passwords", "copy your credentials…"). Shared with the harness scenario that captures the prompt.
  static let passwordAuthReason = "bring over your SigmaOS passwords"

  /// Riding along with "Bring it over": skipped once it has run on this profile.
  static func bringOverIfNeeded(app: AppState) async {
    guard !broughtOver(app) else { return }
    await run(app: app, presentation: .toast)
  }

  /// The import sheet's SigmaOS source: always runs, and shows its result in the sheet's modal layer.
  static func bringOverFromImportSheet(app: AppState, env: CommandEnvironment) async {
    await run(app: app, presentation: .modal(env))
  }

  /// Opens the password import sheet, having first refreshed the SigmaOS login count so the sheet shows the SigmaOS
  /// source only when there are some. The one place the command and Settings open the sheet, so the count is always
  /// fresh when it renders.
  static func presentImportSheet(env: CommandEnvironment) async {
    await refreshPasswordCount(env.backend)
    env.modals.present(.importView(.passwords), keyboardShortcut: false)
  }

  /// Counts this Mac's SigmaOS logins (off the main actor, no Touch ID — metadata only) and caches it on the backend,
  /// for the import sheet and the data offer to gate on. Production only: a dev copy or test run (`isDevOrTestLaunch`)
  /// keeps whatever count its scenario set, and never reads the real keychain. Capped at a few seconds so a stuck
  /// helper can't hold the sheet or the offer from opening — a timeout leaves the count unknown.
  static func refreshPasswordCount(_ backend: DewBackend?) async {
    guard let backend, backend.offersSigmaOSData,
          (NSApp.delegate as? AppDelegate)?.options.isDevOrTestLaunch == false else { return }
    backend.sigmaOSPasswordCount = await SigmaOSPasswordImport.countWithinCap { await SigmaOSPasswordImporter.count() }
  }

  /// What bringing them over as part of an import came to (`ImportSystem.importSigmaOS`, setup's and the import sheet's
  /// SigmaOS source): the page says it, not a toast or modal of its own.
  enum ImportOutcome: Equatable {
    /// Now in Dew's passwords: the ones saved, and the ones already there (kept as they were).
    case brought(Int)
    /// Touch ID was cancelled: nothing was read.
    case declined
    /// The helper couldn't read them.
    case failed
  }

  /// The import's passwords step: one Touch ID sheet, then the helper, then Dew's passwords (`keepingSaved`), and the
  /// marker so "Bring it over" doesn't ask again. Never in a dev copy or test run (`isDevOrTestLaunch`): they don't read
  /// this Mac's real SigmaOS keychain.
  static func bringOverForImport(app: AppState) async -> ImportOutcome {
    guard let passwords = app.passwords, (NSApp.delegate as? AppDelegate)?.options.isDevOrTestLaunch == false else { return .failed }
    guard await passwords.authenticate(reason: passwordAuthReason) else { return .declined }
    let outcome = await SigmaOSPasswordImporter.bringOver()
    guard !outcome.failed else { return .failed }
    var result = PasswordImportResult()
    if !outcome.rows.isEmpty { result = await passwords.importLogins(outcome.rows, keepingSaved: true) }
    if result.failed > 0 { NSLog("SigmaOS import: %d passwords not saved (%@)", result.failed, result.firstFailure ?? "") }
    // None of them saved: the row says they weren't brought over (Try again), not a count of 0. Some saved: the count
    // says how many came, as every browser's import does.
    guard result.saved + result.kept > 0 || result.failed == 0 else { return .failed }
    await markBroughtOver(app)
    return .brought(result.saved + result.kept)
  }

  private enum Presentation { case toast, modal(CommandEnvironment) }

  private static func run(app: AppState, presentation: Presentation) async {
    guard let passwords = app.passwords else { return }
    // Dev copies and automated runs must never read the Mac's real SigmaOS keychain: the same rule that keeps the
    // "Bring over your SigmaOS data?" offer out of them (`LaunchOptions.offersSigmaOSData`, i.e. `!isDevOrTestLaunch`),
    // so even an E2E, engine or mock-backend run of a production-signed build won't read it.
    guard (NSApp.delegate as? AppDelegate)?.options.isDevOrTestLaunch == false else { return }
    // Count fresh here, never a cached value: an earlier offer or sheet may have saved 0 while iCloud Keychain was still
    // syncing on a new Mac, and a later "Bring over" or Settings › Account import in the same session must not silently
    // skip passwords off that stale 0. Still off the main actor, still no Touch ID, still bounded (`countWithinCap`) so a
    // stuck helper can't hold the Touch ID prompt from appearing. nil means unknown — treat it like none, never prompt
    // on a guess.
    let count = await SigmaOSPasswordImport.countWithinCap { await SigmaOSPasswordImporter.count() }
    guard let count, count > 0 else {
      // None, or unknown: the auto path (the offer's "Bring it over") leaves no trace — no Touch ID, no toast. The
      // import sheet's own tap only appears when there were some, but should the count have fallen to 0 since it opened,
      // answer with the calm "nothing here" summary rather than a silent no-op.
      if case .modal = presentation {
        present(SigmaOSPasswordImport.summary(found: 0, saved: 0, kept: 0, failed: 0), app: app, presentation: presentation)
      }
      return
    }
    // One Touch ID sheet before the helper runs, the same gate Dew uses to reveal or export a password. Cancelling backs
    // out: nothing is read.
    guard await passwords.authenticate(reason: passwordAuthReason) else { return }

    app.toasts.post(Toast(id: progressToastID, title: "Bringing over your SigmaOS passwords…", text: "", icon: "key.fill",
                          iconColorRole: .accent, sticky: true))
    let outcome = await SigmaOSPasswordImporter.bringOver()
    app.toasts.dismiss(id: progressToastID)

    if outcome.failed {
      // One plain line, no "helper" jargon; the one step that fixes it (design rule K27) is the summary's "Try again"
      // button, not a recital of the internal reason (`Outcome.failed` still distinguishes a failure from "ran and
      // found none").
      present(SigmaOSPasswordImport.readFailure, app: app, presentation: presentation)
      return
    }

    var result = PasswordImportResult()
    if !outcome.rows.isEmpty { result = await passwords.importLogins(outcome.rows, keepingSaved: true) }
    // The helper read its group: don't ask again on the auto path (the import sheet still runs on demand).
    await markBroughtOver(app)
    present(SigmaOSPasswordImport.summary(found: outcome.rows.count, saved: result.saved, kept: result.kept, failed: result.failed,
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
