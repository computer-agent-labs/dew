import AppKit
import DewCore
import Observation

/// Page tweaks in pages: the plan of the tweaks that run (`PageTweakPlan`) goes to each page
/// whose site has one, through Dew's fixed script (`PageTweakScript`) in Dew's own isolated world for tweaks, when its
/// document starts and again whenever the tweaks change (a switch turned off puts the page back at once). After a page
/// loads, what each tweak found is read back: one that found nothing there "stopped working" (`BrowserLibrary.tweakTrouble`,
/// said in the site menu). A page whose renderer crashes while tweaks ran in it turns those tweaks off, and says so.
@MainActor
final class PageTweakRuntime {
  /// The isolated world tweaks run in: their own, apart from `dew`'s, so neither can disturb the other's state.
  static let world = "dew-tweaks"
  /// How long after a page loads its tweaks are checked: what a page adds as it settles counts.
  var checkDelay: Duration = .seconds(4)

  private weak var services: AppServices?
  private var library: BrowserLibrary? { services?.library }
  private var runtime: TabRuntime? { services?.runtime }
  /// The plan as last sent to every page.
  private var planJSON = "[]"
  /// Pages that were given a plan for their site that wasn't empty, and the tweaks it had: they get every change (an
  /// empty plan puts them back), and a crash turns those tweaks off.
  private var applied: [UUID: Set<UUID>] = [:]
  /// Each page's script for its next documents (`Page.addScriptToEvaluateOnNewDocument`, in the tweaks' world): the plan
  /// it carries and its DevTools identifier. Registered one at a time per page (`registering`).
  private var registered: [UUID: (plan: String, identifier: String)] = [:]
  private var registering: [UUID: Task<Void, Never>] = [:]
  private var installed = false

  init(services: AppServices) {
    self.services = services
  }

  /// Hooks into page loads (chained with the hooks already set), follows the tweaks, and says so when Dew opened with
  /// ⌥ held.
  func install() {
    guard !installed, let runtime else { return }
    installed = true
    let started = runtime.onDocumentLoadStarted, loaded = runtime.onDocumentLoaded, gone = runtime.onBrowserGone
    let crashed = runtime.onTabCrashed
    runtime.onDocumentLoadStarted = { [weak self] id in
      started?(id)
      self?.documentStarted(id)
    }
    runtime.onDocumentLoaded = { [weak self] id in
      loaded?(id)
      self?.documentLoaded(id)
    }
    runtime.onBrowserGone = { [weak self] id in
      gone?(id)
      self?.applied[id] = nil
      self?.registered[id] = nil
      self?.registering.removeValue(forKey: id)?.cancel()
    }
    runtime.onTabCrashed = { [weak self] id, url in
      crashed?(id, url)
      self?.tabCrashed(id, url: url)
    }
    planJSON = PageTweakPlan.json(currentPlan())
    follow()
    if library?.tweaksHeldThisLaunch == true, library?.tweaks.isEmpty == false { showHeldToast() }
  }

  // MARK: The plan

  private func currentPlan() -> [[String: Any]] { PageTweakPlan.plan(library?.activeTweaks ?? []) }

  /// Watches what the plan is made of (the tweaks, their switches, "Turn off all tweaks", the ⌥ start); a change sends
  /// the new plan to every page it concerns.
  private func follow() {
    withObservationTracking { _ = currentPlan() } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let json = PageTweakPlan.json(currentPlan())
        if json != planJSON {
          planJSON = json
          applyEverywhere()
        }
        follow()
      }
    }
  }

  /// The new plan to every page: for its next documents, and now to the ones that have tweaks or had some.
  private func applyEverywhere() {
    guard let runtime else { return }
    for id in runtime.tabIDsWithBrowsers {
      register(id)
      if applied[id] != nil || !tweaksHere(id).isEmpty { apply(to: id) }
    }
  }

  /// The page's documents from now on start with the plan (the script picks the tweaks of the site it's on): registered
  /// again when the plan changes, the old one taken out. A page that has never had tweaks gets it too, so following a
  /// link to a site with tweaks needs nothing more. Nothing to register while there are no page tweaks at all.
  private func register(_ id: UUID) {
    guard registered[id]?.plan != planJSON, runtime?.browser(forTabID: id) != nil else { return }
    if registered[id] == nil, planJSON == "[]" { return }
    let plan = planJSON
    let previous = registering[id]
    registering[id] = Task { @MainActor [weak self] in
      await previous?.value
      guard let self, !Task.isCancelled, registered[id]?.plan != plan, let browser = runtime?.browser(forTabID: id) else { return }
      if let old = registered[id]?.identifier {
        _ = try? await browser.devToolsMethod("Page.removeScriptToEvaluateOnNewDocument", params: ["identifier": old])
      }
      registered[id] = nil
      guard plan != "[]", let answer = try? await browser.devToolsMethod("Page.addScriptToEvaluateOnNewDocument", params: [
        "source": PageTweakScript.apply(plan), "worldName": Self.world,
      ]), let identifier = Self.object(answer)["identifier"] as? String else { return }
      registered[id] = (plan, identifier)
    }
  }

  /// The tweaks that run on `id`'s page's site now.
  private func tweaksHere(_ id: UUID) -> [Tweak] {
    guard let library, let host = SiteMatching.host(of: page(id)?.url) else { return [] }
    return library.activeTweaks.filter { PageTweakPlan.applies($0, toHost: host) }
  }

  private func page(_ id: UUID) -> BrowserTab? { library?.tab(withID: id) }

  private func apply(to id: UUID) {
    guard let browser = runtime?.browser(forTabID: id) else { return }
    let here = Set(tweaksHere(id).map(\.id))
    applied[id] = here.isEmpty ? nil : here
    let script = PageTweakScript.apply(planJSON)
    Task { @MainActor in _ = try? await Self.evaluate(browser, script) }
  }

  // MARK: Pages

  /// A document starts: the plan is in it already (registered for the page's documents) when the page had it before
  /// this one; a page's first document gets it now, and again once loaded (`documentLoaded`).
  private func documentStarted(_ id: UUID) {
    applied[id] = nil
    register(id)
    if !tweaksHere(id).isEmpty { apply(to: id) }
  }

  /// What each of the page's tweaks found, once it has settled: none found anything it acts on → it stopped working here;
  /// found again → fine again.
  private func documentLoaded(_ id: UUID) {
    if !tweaksHere(id).isEmpty { apply(to: id) }
    guard applied[id] != nil, let tab = page(id) else { return }
    let generation = tab.liveState.documentGeneration
    Task { @MainActor [weak self] in
      guard let delay = self?.checkDelay else { return }
      try? await Task.sleep(for: delay)
      guard let self, tab.liveState.documentGeneration == generation, let browser = runtime?.browser(forTabID: id),
            let found = try? await Self.evaluate(browser, PageTweakScript.report) as? [String: Any] else { return }
      noteFound(found)
    }
  }

  /// `found` as the page script reports it (`{id: {found, targeted}}`).
  func noteFound(_ found: [String: Any]) {
    guard let library else { return }
    for (key, value) in found {
      guard let id = UUID(uuidString: key), let report = value as? [String: Any], report["targeted"] as? Bool == true else { continue }
      let count = (report["found"] as? NSNumber)?.intValue ?? 0
      if count == 0 {
        if library.tweakTrouble[id] == nil { library.tweakTrouble[id] = .stoppedMatching }
      } else if library.tweakTrouble[id] != nil {
        library.tweakTrouble[id] = nil
      }
    }
  }

  /// The page crashed while tweaks ran in it: they turn off (they may be why), with a toast that turns them back on.
  private func tabCrashed(_ id: UUID, url: URL?) {
    guard let ran = applied.removeValue(forKey: id), let library else { return }
    let tweaks = library.tweaks.filter { ran.contains($0.id) && $0.isOn }
    guard !tweaks.isEmpty else { return }
    for t in tweaks { library.setTweak(t.id, on: false) }
    let site = SiteMatching.host(of: url).map { SiteMatching.site(of: $0) } ?? tweaks[0].recipe.scope.site ?? "The page"
    let title = tweaks.count == 1 ? "Turned off \(tweaks[0].recipe.name)" : "Turned off \(tweaks.count) tweaks"
    let ids = tweaks.map(\.id)
    services?.windows.present(toast: ActionToast(title: title, subtitle: "\(site) stopped while \(tweaks.count == 1 ? "it" : "they") ran",
                                                 icon: "wand.and.stars", sentiment: .negative, actionTitle: "Turn back on",
                                                 action: { [weak library] in for id in ids { library?.setTweak(id, on: true) } }))
  }

  /// "Tweaks are off for now", with Turn back on: at launch, when Dew opened with ⌥ held.
  func showHeldToast() {
    Task { @MainActor [weak self] in
      // Once a window is up to show it.
      try? await Task.sleep(for: .seconds(1))
      guard let self, let library, library.tweaksHeldThisLaunch else { return }
      services?.windows.present(toast: ActionToast(title: "Tweaks are off for now", subtitle: "You held ⌥ as Dew opened",
                                                   icon: "wand.and.stars", actionTitle: "Turn back on",
                                                   action: { [weak library] in library?.setAllTweaksOff(false) }))
    }
  }

  // MARK: Dew's world for tweaks

  /// Runs `script` in the tweaks' isolated world of the page's main frame; its result as JSON gives it.
  static func object(_ json: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:] }

  static func evaluate(_ browser: any BrowserHandle, _ script: String) async throws -> Any? {
    let tree = object(try await browser.devToolsMethod("Page.getFrameTree", params: [:]))
    guard let frame = ((tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String else { return nil }
    let isolated = object(try await browser.devToolsMethod("Page.createIsolatedWorld", params: ["frameId": frame, "worldName": Self.world]))
    guard let context = (isolated["executionContextId"] as? NSNumber)?.intValue else { return nil }
    let answer = object(try await browser.devToolsMethod("Runtime.evaluate", params: [
      "expression": script, "contextId": context, "returnByValue": true,
    ]))
    return (answer["result"] as? [String: Any])?["value"]
  }
}
