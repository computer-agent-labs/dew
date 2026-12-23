import AppKit
import DewCore

/// Settings › General › Updates' "Fixes you follow": one row, shown only while the account follows a fix that hasn't
/// come yet, with how many beside its chevron. It opens the list over Settings (a sheet, design rule K14), each fix with
/// how it's followed and Stop. Stopping the last one closes the list. The state is `FixLinksStore.followed`.
@MainActor
enum FollowedFixesSettings {
  static let title = "Fixes you follow"

  /// The fixes the list shows: followed, and not in this version yet (What's new said those), and the test build this
  /// Mac is going back from once its follow is gone (the link taken back), so the list says so.
  static func shown(_ fixes: FixLinksStore) -> [DewFix] {
    var shown = fixes.stillComing
    if let testBuild = fixes.testBuild, !shown.contains(where: { $0.token == testBuild.token }),
       fixes.testBuildStatus(testBuild.with(mode: nil)) != nil {
      shown.append(testBuild.with(mode: nil))
    }
    return shown
  }

  /// The row, or none while nothing is followed.
  static func rows(fixes: FixLinksStore?, env: CommandEnvironment, app: AppState) -> [Settings.Row] {
    guard let fixes else { return [] }
    let count = shown(fixes).count
    guard count > 0 else { return [] }
    return [Settings.Row(title: title, control: .link(value: "\(count)", id: "settings.fixes") { open(fixes: fixes, env: env, app: app) })]
  }

  private static func open(fixes: FixLinksStore, env: CommandEnvironment, app: AppState) {
    guard let sheets = PreferencesView.sheets(for: env) else { return }
    let content = SettingsPage(app: app, id: "fixes") {
      [Settings.Group(title: nil, footer: nil, rows: shown(fixes).map { row($0, fixes: fixes, app: app) })]
    }
    // As tall as its rows (capped, and it scrolls past that), not the panel's one size: a fix or two would sit in an
    // empty box.
    var sheet = SettingsSheet(id: "fixes", kind: .panel(title: title, content: content, footer: nil)).sized(to: content)
    // A fix stopped here, or by the check-in or another Mac: the list again, and once it's empty, back to Settings.
    if let watching { NotificationCenter.default.removeObserver(watching) }
    let watch = NotificationCenter.default.addObserver(forName: FixLinksStore.didChange, object: nil, queue: .main) {
      [weak content, weak sheets, token = sheet.token] _ in
      MainActor.assumeIsolated {
        if shown(fixes).isEmpty { sheets?.closeSheet(ifShowing: token) } else { content?.reload() }
      }
    }
    watching = watch
    sheet.onClose = {
      NotificationCenter.default.removeObserver(watch)
      if watching === watch { watching = nil }
    }
    sheets.present(sheet: sheet)
  }

  /// The open list's watch on `FixLinksStore.didChange`, until the list closes.
  private static var watching: NSObjectProtocol?

  /// A fix: its name, how it's followed, and Stop (Go back while trying its test build, as its sheet says it). Going
  /// back from its test build has nothing to stop: it says where this Mac is going.
  static func row(_ fix: DewFix, fixes: FixLinksStore, app: AppState) -> Settings.Row {
    let status = fixes.testBuildStatus(fix)
    let stop = Settings.Control.button(title: status == .trying ? "Go back" : "Stop", prominent: false,
                                       id: "settings.fix.\(fix.token)") { [weak app] in
      stop(fix, fixes: fixes, app: app)
    }
    switch status {
    case .trying?:
      return Settings.Row(title: fix.name, subtitle: TestBuilds.words(.trying), control: stop)
    case let status?:
      return Settings.Row(title: fix.name, subtitle: TestBuilds.words(status), control: .none)
    case nil:
      let early = fix.mode == .early && AppState.canGetFixEarly()
      return Settings.Row(title: fix.name,
                          subtitle: early ? "Getting the fix early from Nightly, then back to your usual updates."
                            : "Following the fix. What's new tells you when it arrives.",
                          control: stop)
    }
  }

  /// Stop, and on a failure its toast's Try again (design rule K27); the list drops the row once it's stopped.
  private static func stop(_ fix: DewFix, fixes: FixLinksStore, app: AppState?) {
    Task { @MainActor [weak app] in
      do { try await fixes.stop(fix) } catch {
        app?.fixFailed(error, title: "Couldn't stop following the fix") { [weak app] in stop(fix, fixes: fixes, app: app) }
      }
    }
  }
}
