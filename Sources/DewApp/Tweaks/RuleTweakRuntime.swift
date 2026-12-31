import AppKit
import DewCore

/// Rule tweaks in the app: hooks `PageRules` to the pages' loads, addresses and visibility, and reads a page from Dew's
/// isolated world, which the page can't see or answer for.
@MainActor
final class RuleTweakRuntime {
  private weak var services: AppServices?
  private var rules: PageRules?
  private var observers: [any NSObjectProtocol] = []
  private var tweaks: StateObservation?
  /// The pages a rule says need the person (`NeedsYou` shows them).
  let needs: PageNeeds

  init(services: AppServices) {
    self.services = services
    needs = PageNeeds(library: services.library)
  }

  /// What the page in `browser` says to `questions`; nil when it can't be read.
  static func read(_ browser: any BrowserHandle, _ questions: [PageQuestion]) async -> PageReading? {
    let script = PageReading.script(questions), waits = questions.contains { $0.fresh != nil }
    return PageReading(try? await PageTweakRuntime.evaluate(browser, script, awaitsPromise: waits), count: questions.count)
  }

  func install() {
    guard rules == nil, let services else { return }
    let runtime = services.runtime
    let rules = PageRules(runtime: runtime, library: services.library, actions: services.actions, offered: { [weak services] in
      services?.suggestions?.mayOffer(GitHubRuleSuggestions.kind) == true ? [GitHubRuleSuggestions.recipe] : []
    }, needs: needs, inFront: { PanelKeyboard.appIsActive && PanelKeyboard.dewInFront && !NSApp.isHidden }, read: Self.read)
    self.rules = rules
    rules.onNeed = { [weak services] in services?.needsYou.pageNeedsYou($0) }
    let loaded = runtime.onDocumentLoaded, gone = runtime.onBrowserGone
    let visited = runtime.onVisitRecorded, visible = runtime.onVisibleTabsChanged
    runtime.onDocumentLoaded = { [weak rules] id in
      loaded?(id)
      rules?.look(at: id)
    }
    runtime.onBrowserGone = { [weak rules] id in
      gone?(id)
      rules?.browserGone(id)
    }
    // Many sites go from a list to a page of it without loading a new document.
    runtime.onVisitRecorded = { [weak rules] result, id in
      visited?(result, id)
      rules?.look(at: id)
    }
    runtime.onVisibleTabsChanged = { [weak rules] tabs in
      visible?(tabs)
      rules?.visiblePagesChanged()
    }
    // Something may have changed elsewhere (another app, a phone) while Dew was behind.
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak rules] _ in
      MainActor.assumeIsolated { rules?.personCameBack() }
    })
    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak rules] _ in
      MainActor.assumeIsolated { rules?.personLeft() }
    })
    let library = services.library
    tweaks = StateObservation(read: { [weak library] in
      _ = library?.tweaksAllOff
      _ = library?.tweaks
    }, changed: { [weak rules] _ in rules?.rulesChanged() })
    rules.visiblePagesChanged()
    rules.rulesChanged()
  }

  /// Whether Dew saw what `trigger` waits for happen on this page (a suggestion's one reason).
  func saw(_ trigger: RuleTrigger, on tab: BrowserTab) -> Bool { rules?.saw(trigger, on: tab) == true }
}
