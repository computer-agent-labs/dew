import AppKit
import DewCore

/// Fix links from the Dew team (`DewFixLink`): `https://dewbrowser.com/fix/<token>`
/// (a page's link, or one from another app while Dew is the default browser) or `dew://fix/<token>` (the page's Open in
/// Dew button). Dew shows the fix's sheet: Follow (told in What's new when it reaches the person's updates) or Get it
/// early (Nightly until this account's Macs have it, `FixWatches`). The link reaches here through `handleOwnLink`, which
/// holds it until the person is in.
extension AppState {
  /// This build can get a fix early: it reads a Nightly feed (`NightlyUpdates.isAvailable`). E2E runs of a development
  /// build (no feed) set it to show the sheet and Settings as a published build has them.
  static var canGetFixEarly: () -> Bool = { NightlyUpdates.isAvailable() }
  /// This Mac can take a fix's test build (`TestBuilds`): a published build (it updates), on Apple silicon (test builds
  /// are made for it alone). E2E runs of a development build set it.
  static var canTryTestBuild: () -> Bool = { AppVersion.isPublished() && AppcastFeed.isAppleSilicon }

  /// The fix's sheet, once the person is in (`openOwnLink` holds the link until then).
  func openFixLink(_ token: String) {
    guard let backend else { return }
    Task { @MainActor [weak self, weak backend] in
      guard let backend else { return }
      do {
        self?.presentFixSheet(try await backend.fixes.look(token))
      } catch {
        self?.fixFailed(error, title: "Couldn't open the fix") { [weak self] in self?.openFixLink(token) }
      }
    }
  }

  /// The fix's sheet (`FixOffer`): what it says and offers depends on where the fix is, how the account follows it and
  /// whether this Mac has it.
  func presentFixSheet(_ answer: DewAPIClient.FixAnswer, currentBuild: Int? = AppVersion.build()) {
    guard let modals = commandSystem?.env.modals else { return }
    let offer = FixOffer(answer: answer, currentBuild: currentBuild, nightlyOn: NightlyUpdates.isAvailable() && NightlyUpdates.isOn(),
                         canGetEarly: Self.canGetFixEarly(), canTry: Self.canTryTestBuild(),
                         installed: AppVersion.bundleParts(),
                         testBuild: backend?.fixes.testBuildStatus(answer.fix.with(mode: answer.following)))
    let fix = answer.fix
    let buttons = offer.choices.map { choice -> ModalButton in
      // The main one in the accent; the rest are its quiet partners (design rule K7), and only Not now answers Esc (never Stop).
      let style: ModalButton.Style = choice == offer.main ? .mainAction : .cancelAction
      return ModalButton(title: Self.fixButtonTitle(choice), style: style, shortcutEnabled: choice == offer.main || choice == .notNow) {
        [weak self, weak modals] in
        modals?.dismiss()
        self?.runFixChoice(choice, fix: fix)
      }
    }
    modals.present(.modalAlert(ModalContent(title: offer.title, icon: .symbol("wrench.and.screwdriver.fill"), text: offer.text, buttons: buttons,
                                            equalButtons: true), large: false))
  }

  static func fixButtonTitle(_ choice: FixOffer.Choice) -> String {
    switch choice {
    case .notNow: return "Not now"
    case .follow: return "Follow"
    // Design exception W5: three words, the action's name on the fix page and in Help; "Get early" doesn't read as a verb.
    case .early: return "Get it early"
    // Design exception W5: three words, as Get it early; "Try" alone doesn't say it's now.
    case .tryIt: return "Try it now"
    case .stop: return "Stop"
    case .done: return "Done"
    case .goBack: return "Go back"
    case .gotIt: return "Got it"
    }
  }

  /// The toast after Follow, Get it early or Try it now.
  static func fixFollowedToast(_ answer: DewAPIClient.FixAnswer) -> (String, String?) {
    switch (answer.following, answer.fix.state) {
    case (.tryIt?, _): return ("Getting the test build", "Dew downloads it now. It isn't released yet.")
    case (.early?, .waiting): return ("Getting the fix early", "Dew gets it from Nightly as soon as it's out.")
    case (.early?, _): return ("Getting the fix early", "Dew downloads it from Nightly now.")
    default: return ("Following the fix", "What's new tells you when it arrives.")
    }
  }

  /// Follow, Get it early or Stop from the fix's sheet, and again from its failure toast's Try again.
  func runFixChoice(_ choice: FixOffer.Choice, fix: DewFix) {
    guard let backend, ![.notNow, .done, .gotIt].contains(choice) else { return }
    Task { @MainActor [weak self, weak backend] in
      guard let backend else { return }
      do {
        if [.stop, .goBack].contains(choice) {
          try await backend.fixes.stop(fix)
          backend.toast?("Stopped following the fix", nil, "checkmark.circle.fill", false)
        } else {
          let mode: DewFix.Mode = choice == .early ? .early : choice == .tryIt ? .tryIt : .follow
          let answer = try await backend.fixes.follow(fix, mode: mode)
          let (title, subtitle) = Self.fixFollowedToast(answer)
          backend.toast?(title, subtitle, "checkmark.circle.fill", false)
        }
      } catch {
        let title = [.stop, .goBack].contains(choice) ? "Couldn't stop following the fix" : choice == .early ? "Couldn't get the fix early"
          : choice == .tryIt ? "Couldn't get the test build" : "Couldn't follow the fix"
        if choice == .tryIt, DewAPIClient.testBuildGone(error) {
          // Ended, or full: nothing to try again.
          self?.activeApp.toasts.post(Toast(id: Self.fixFailedToast, title: title, text: "The test build isn't available any more.",
                                            icon: "exclamationmark.triangle.fill", iconColorRole: .failure, showsDismissButton: true))
          return
        }
        self?.fixFailed(error, title: title) { [weak self] in self?.runFixChoice(choice, fix: fix) }
      }
    }
  }

  static let fixFailedToast = "fix.failed"

  /// A fix action that failed, as a failure toast (design rule K27): what failed, a lost connection's fix or the server's
  /// words, and Try again, which does it again. A link that's gone can't be retried: it says to ask for a new one.
  /// Another failure takes its place.
  func fixFailed(_ error: Error, title: String, retry: @escaping @MainActor @Sendable () -> Void) {
    let toasts = activeApp.toasts
    toasts.dismiss(id: Self.fixFailedToast)
    if case .http(let status, _)? = error as? DewAPIError, status == 404 {
      toasts.post(Toast(id: Self.fixFailedToast, title: "This link doesn't work any more", text: "Ask the Dew team for a new one.",
                        icon: "exclamationmark.triangle.fill", iconColorRole: .failure, showsDismissButton: true))
      return
    }
    toasts.post(Toast(id: Self.fixFailedToast, title: title, text: ReportRetry.words(error, otherwise: ""),
                      icon: "exclamationmark.triangle.fill", iconColorRole: .failure, showsDismissButton: true,
                      action: Toast.Action(title: "Try again") { retry() }))
  }
}
