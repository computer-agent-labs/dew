import AppKit
import DewCore

/// Pages asked before the person's action leaves them: a page with unsaved changes asks first, as in Chrome ("Leave
/// site?", its beforeunload; Chromium patch 0087 asks without closing it). `TabRuntime.askBeforeLeaving` asks the pages
/// and holds their dialogs; here the one question shows, and its answer is every page's.
extension AppEffects {
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) {
    app.runtime.askBeforeLeaving(pages, action, go: go)
  }

  /// Dew is quitting or opening another account's data.
  var isEnding: Bool { (NSApp.delegate as? AppDelegate)?.leavesPagesWithoutAsking == true }

  /// A job's unseen page never asks: its work doesn't wait on a question nobody is there to answer.
  func leavesWithoutAsking(_ tab: BrowserTab) -> Bool {
    AppExtras.needsYouAgents?.isUnseenJobPage(tab, services: app.services) == true
  }

  /// The one question: over the page when one page asked and it's on screen (wherever it shows: a pane, a mini-window),
  /// else in this window, naming the pages. Esc and a click beside it are Stay (design rule K8).
  func ask(leaving question: LeaveQuestion) {
    let page = question.pages.count == 1 ? question.pages.first : nil
    let presenter = page.flatMap { app.runtime.isOnScreen($0) ? modals(for: $0) : nil } ?? app.modals
    let shown = ShownQuestion(presenter)
    let request = LeaveCopy.confirmation(for: question) { leave in
      question.answer(leave: leave)
      shown.remove()
    }
    let modal = ModalPresenter.Modal.confirmation(request)
    shown.id = modal.id
    question.onWithdrawn = { shown.remove() }
    presenter.present(modal, for: page?.id)
  }
}

/// Where a question shows, to take it down once answered.
@MainActor
private final class ShownQuestion {
  weak var presenter: ModalPresenter?
  var id = ""
  init(_ presenter: ModalPresenter) { self.presenter = presenter }
  func remove() { presenter?.remove(id: id) }
}

/// The words of the question before pages are left (design rules W1, W2, W5): what happens to them, the site that
/// asked, and a verb on each button.
@MainActor
enum LeaveCopy {
  /// The icon, in the danger color (design rule K8: a destructive confirm).
  static let icon = PromptCopy.fallbackAlertIcon

  static func confirmation(for question: LeaveQuestion, answer: @escaping @MainActor @Sendable (Bool) -> Void) -> ConfirmationRequest {
    let one = question.pages.count == 1
    let sites = names(question.pages)
    let lost = "changes you made on \(sites) may not be saved."
    let title: String, message: String, verb: String
    switch question.action {
    case .close:
      title = one ? "Close this page?" : "Close these pages?"
      message = "Changes you made on \(sites) may not be saved."
      verb = "Close"
    case .move(let profile):
      title = one ? "Move this page?" : "Move these pages?"
      message = "\(one ? "It opens" : "They open") again in **\(profile)**, so \(lost)"
      verb = "Move"
    case .changeProfile(let profile):
      title = "Change profile?"
      message = "\(one ? "A page opens" : "Pages open") again in **\(profile)**, so \(lost)"
      verb = "Change"
    case .incognito(let on, let profile):
      title = on ? "Turn on Incognito?" : "Turn off Incognito?"
      message = "\(one ? "A page opens" : "Pages open") again in **\(profile)**, so \(lost)"
      verb = on ? "Turn On" : "Turn Off"
    case .deleteProfile(let profile):
      title = "Delete profile?"
      message = "\(one ? "A page" : "Pages") on **\(profile)** \(one ? "opens" : "open") again in another profile, so \(lost)"
      verb = "Delete"
    }
    let items = one ? [] : question.pages.map { page in
      ConfirmationRequest.Item(icon: "doc", title: page.titleForTabRow, detail: PromptCopy.host(page.url))
    }
    return ConfirmationRequest(
      title: title, message: message, icon: icon, items: items,
      buttons: [
        .init(title: verb, style: .danger, keyboardShortcut: ["return"]) { answer(true) },
        .init(title: "Stay", style: .cancel) { answer(false) },
      ],
      buttonsShareRow: true, iconIsDanger: true, onDismiss: { answer(false) })
  }

  /// The sites that asked, by host: "docs.google.com", "docs.google.com and mail.google.com", "docs.google.com,
  /// mail.google.com and 2 more".
  static func names(_ pages: [BrowserTab]) -> String { names(pages.map(\.url)) }

  static func names(_ urls: [URL?]) -> String {
    var seen = Set<String>()
    let hosts = urls.map { PromptCopy.host($0) }.filter { seen.insert($0).inserted }.map { "**\($0)**" }
    switch hosts.count {
    case 0: return "this page"
    case 1: return hosts[0]
    case 2: return "\(hosts[0]) and \(hosts[1])"
    default: return "\(hosts[0]), \(hosts[1]) and \(hosts.count - 2) more"
    }
  }

  /// A page's own "Leave site?" (a reload, a link, a typed address, Back or Forward): its card over the page.
  static func pageDialog(isReload: Bool, origin: URL?) -> (title: String, message: String, verb: String) {
    let message = "Changes you made on **\(PromptCopy.host(origin))** may not be saved."
    return isReload ? ("Reload this page?", message, "Reload") : ("Leave this page?", message, "Leave")
  }
}

/// The words of the question before Change or Choose interrupts other pages (`ClientCertificateInterruption`): only what
/// applies now, by name.
@MainActor
enum CertificateWarningCopy {
  /// `answer`: the card's id, to take it down (it never closes itself), and whether to go on.
  static func confirmation(_ interruption: ClientCertificateInterruption, isAnother: Bool, on page: any BrowserHandle,
                           answer: @escaping @MainActor @Sendable (String, Bool) -> Void) -> ConfirmationRequest {
    let title = isAnother ? "Choose a different certificate?" : "Choose a certificate?", id = "confirm.\(title)"
    return ConfirmationRequest(
      title: title, message: message(interruption, on: page), icon: LeaveCopy.icon,
      buttons: [
        .init(title: "Choose certificate", style: .danger, keyboardShortcut: ["return"]) { answer(id, true) },
        .init(title: "Cancel", style: .cancel) { answer(id, false) },
      ],
      personOnly: true, buttonsShareRow: true, iconIsDanger: true)
  }

  // Design exception W6: up to three kinds of loss, the other pages' in two sentences; each only when it applies.
  static func message(_ interruption: ClientCertificateInterruption, on page: any BrowserHandle) -> String {
    var lines: [String] = []
    switch interruption.downloads.count {
    case 0: break
    // The site names the file: without its asterisks it can't end the bold and add a link of its own.
    case 1: lines.append("**\(interruption.downloads[0].replacingOccurrences(of: "*", with: ""))** will stop downloading.")
    default: lines.append("**\(interruption.downloads.count) downloads** will stop.")
    }
    if !interruption.pages.isEmpty {
      // A Chromium page isn't one of them: no "other" there. Only this site's own pages: nothing but this site to name.
      let every = page.pageEngine == .webkit ? "every other" : "every"
      let here = page.state.lastError?.failedURL ?? page.state.url
      let onlyThisSite = Set(interruption.pages.map { PromptCopy.host($0) }) == [PromptCopy.host(here)]
      lines.append("This disconnects \(every) WebKit page open in this profile\(onlyThisSite ? "" : ", not just this site"): \(LeaveCopy.names(interruption.pages)).")
      lines.append("Uploads will stop, and calls, chats or videos may cut out.")
    }
    if interruption.thisPage { lines.append("This page will load again, so anything you entered or are uploading here may be lost.") }
    return lines.joined(separator: " ")
  }
}
