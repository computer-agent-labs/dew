import Foundation
import Observation

/// A page a rule says needs the person (`needs-you`): its card shows it until they look at the page.
public struct PageNeed: Identifiable {
  /// Each time anew: a card closed with its ✕ is that one only.
  public let id = UUID()
  public let created = Date()
  public let rule: UUID
  public weak var tab: BrowserTab?
  /// What it told of: "“Changes requested” on github.com" (`TweakWords.news`), and what the page was about.
  public let trigger: RuleTrigger
  let thing: String
}

private extension TweakRecipe {
  /// What `tab`'s page is about to this rule; nil: not a page it's for.
  @MainActor func thing(on tab: BrowserTab) -> String? {
    guard let trigger, PageTweakPlan.covers(scope.site, host: tab.url?.host()), scope.workspaceID == nil || scope.workspaceID == tab.workspace?.id else { return nil }
    return trigger.thing(tab.url)
  }
}

/// The pages that need the person now, for the needs-you cards.
@MainActor
@Observable
public final class PageNeeds {
  fileprivate(set) var all: [PageNeed] = []
  @ObservationIgnored private let library: BrowserLibrary

  public init(library: BrowserLibrary) { self.library = library }

  /// Those whose page is still open, about the same thing and not incognito, and whose rule is on and still tells of it.
  /// A favorite's waits while an incognito workspace is in front.
  public var open: [PageNeed] {
    guard !all.isEmpty else { return [] }
    let hidden = library.currentWorkspace?.isPrivate == true
    return standing.filter { !(hidden && $0.tab?.isFavorite == true) }
  }

  /// Those and the ones that only wait: not settled, so a card closed with its ✕ stays closed.
  public var standing: [PageNeed] {
    guard !all.isEmpty else { return [] }
    let on = library.activeTweaks
    return all.filter { need in
      guard let tab = need.tab, !tab.liveState.pendingDeletion, !tab.isPrivatePage, tab.workspace != nil || tab.isFavorite,
            let recipe = on.first(where: { $0.id == need.rule })?.recipe else { return false }
      return recipe.trigger == need.trigger && recipe.ruleAction == .needsYou && recipe.thing(on: tab) == need.thing
    }
  }
}

/// Runs the rule tweaks: when a page has what a rule waits for, closes or moves it a few seconds after the person left it, or
/// tells them (`needs`).
///
/// A rule that waits for a change ("had this, then has that") acts only on a page Dew saw both on, in that order: one
/// that already has it when it's opened is there to be read. A page is read when it loads, when its address changes, and
/// when it's shown or left. One left in the background is read again when the person moves between pages or comes back to
/// Dew (`personMoved`), at most every `readEvery`. A page that can't be read stays.
///
/// A rule that tells them is for when they're elsewhere: only its pages, already open, are also read every `tellEvery`, from
/// the page itself. A page can go on showing how it was, so a pull request's label is asked for too, with its own link
/// preview (`FreshLook`): no other site is asked. No such rule or page: nothing runs while they do nothing.
@MainActor
public final class PageRules {
  /// A trigger, what this page is about to it, and the rule that has it (none: only a suggestion would).
  private struct Watch: Equatable {
    struct Rule: Equatable {
      var id: UUID, action: RuleTweakStep
    }
    var trigger: RuleTrigger
    var thing: String
    var rule: Rule?
    var tells: Bool { rule?.action == .needsYou }
  }
  /// What was seen of a trigger on a page.
  private struct Seen {
    var thing: String
    /// The sign-ins it was read with: another account's page starts over.
    var profile: ProfileKind
    var before = false, now = false
    /// The person had the page in front of them.
    var shown = false
    /// The page, done loading, didn't have it: having it then is news.
    var lacked = false
    /// The person was told, or was looking at it.
    var told = false
  }
  private struct Page {
    weak var tab: BrowserTab?
    var seen: [RuleTrigger: Seen] = [:]
    var readAt = 0
  }
  /// A rule that moved a page about this thing: it's done with it, wherever the person puts it next.
  private struct Moved: Hashable {
    var rule: UUID
    var thing: String
  }

  private let runtime: TabRuntime
  private let library: BrowserLibrary
  private let actions: BrowserActions
  private let read: @MainActor (_ browser: any BrowserHandle, _ questions: [PageQuestion]) async -> PageReading?
  private let sleep: @MainActor (Duration) async -> Void
  /// Rules not kept yet that a suggestion may still be made for: their pages are read too, and nothing else happens.
  private let offered: @MainActor () -> [TweakRecipe]
  /// The person can see Dew's windows: it's the app in front.
  private let inFront: @MainActor () -> Bool
  /// The pages a rule says need the person, and a call for each as it comes up.
  public let needs: PageNeeds
  public var onNeed: (@MainActor (PageNeed) -> Void)?
  private var pages: [UUID: Page] = [:]
  /// Pages closed here, and their address: brought back, one stays for as long as Dew runs.
  private var kept: [UUID: URL] = [:]
  private var moved: [UUID: Set<Moved>] = [:]
  /// Each closed page's own close: a toast's Undo is for that one only, never a later close of the same page.
  private var closes: [UUID: UUID] = [:]
  private var looks: [UUID: Task<Void, Never>] = [:]
  /// The wait before a rule acts on a page, and what it waits to do.
  private var timers: [UUID: (task: Task<Void, Never>, watch: Watch)] = [:]
  private var shown: Set<UUID> = []
  /// A site draws parts of a page after it loads: one with nothing a rule looks for yet is read again after these.
  static let retries: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]
  /// The background pages are read at most this often, and this many at a time.
  static let readEvery: Duration = .seconds(30)
  static let mostRead = 20
  /// The round of reading, then its wait: a move meanwhile reads once more at its end.
  private var round: Task<Void, Never>?
  private var roundAgain = false
  /// The pages a rule tells about are read this often, those read longest ago first.
  static let tellEvery: Duration = .seconds(60)
  private var telling: Task<Void, Never>?
  private var readings = 0
  /// This many of them stay loaded while they wait, whatever "Unload unused pages" says: an unloaded page has no news.
  static let mostAwake = 5
  private var awake: Set<UUID> = []

  public init(runtime: TabRuntime, library: BrowserLibrary, actions: BrowserActions, offered: @escaping @MainActor () -> [TweakRecipe],
              needs: PageNeeds? = nil, inFront: @escaping @MainActor () -> Bool = { true },
              read: @escaping @MainActor (_ browser: any BrowserHandle, _ questions: [PageQuestion]) async -> PageReading?,
              sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
    self.runtime = runtime; self.library = library; self.actions = actions; self.offered = offered
    self.inFront = inFront; self.read = read; self.sleep = sleep
    self.needs = needs ?? PageNeeds(library: library)
    runtime.staysForRule = { [weak self] in self?.awake.contains($0) == true }
  }

  /// Whether Dew saw what `trigger` waits for happen on this page.
  public func saw(_ trigger: RuleTrigger, on tab: BrowserTab) -> Bool {
    guard let seen = pages[tab.id]?.seen[trigger] else { return false }
    return seen.now && seen.thing == trigger.thing(tab.url) && seen.profile == runtime.expectedProfile(for: tab)
  }

  /// The pages on screen changed (`TabRuntime.onVisibleTabsChanged`).
  public func visiblePagesChanged() {
    // An incognito workspace in front may have left it nothing to read.
    defer { keepTelling() }
    let now = runtime.visibleTabIDs
    guard now != shown else { return }
    let before = shown
    shown = now
    for id in now.subtracting(before) {
      cancelTimer(id)
      closes[id] = nil
      for trigger in pages[id]?.seen.keys.map({ $0 }) ?? [] { pages[id]?.seen[trigger]?.shown = true }
      look(at: id)
    }
    for id in before.subtracting(now) { look(at: id, leaving: true) }
    lookedAt()
    personMoved()
  }

  /// The person came back to Dew.
  public func personCameBack() {
    lookedAt()
    personMoved()
  }

  /// The person went to another app: what the pages on screen say now, they saw.
  public func personLeft() {
    for id in shown { look(at: id, leaving: true) }
  }

  /// The tweaks changed: a wait for one that isn't so any more ends, cards of one that's off go, and pages already open that
  /// a rule now tells about are looked at too.
  public func rulesChanged() {
    dropStaleNeeds()
    for (id, wait) in timers {
      guard let tab = runtime.anyTab(withID: id), !watches(tab).contains(wait.watch) else { continue }
      cancelTimer(id)
      actSoon(tab)
    }
    keepAwake()
    guard library.activeTweaks.contains(where: { $0.recipe.ruleAction == .needsYou }) else { return }
    for tab in runtime.loadedTabs where looks[tab.id] == nil {
      if watches(tab).contains(where: { $0.tells && pages[tab.id]?.seen[$0.trigger] == nil }) { look(at: tab.id) }
    }
    keepTelling()
  }

  private func dropStaleNeeds() {
    guard !needs.all.isEmpty else { return }
    let standing = Set(needs.standing.map(\.id))
    if standing.count < needs.all.count { needs.all.removeAll { !standing.contains($0.id) } }
  }

  /// The pages in front of them need them no more.
  private func lookedAt() {
    guard !needs.all.isEmpty, inFront() else { return }
    needs.all.removeAll { need in need.tab.map { shown.contains($0.id) } ?? true }
  }

  /// The person moved to another page, or came back to Dew: reads the pages in the background that a rule waits on.
  public func personMoved() {
    guard round == nil else {
      roundAgain = true
      return
    }
    let waiting = waitingInBackground()
    guard !waiting.isEmpty else { return }
    round = Task { [weak self] in
      for id in waiting {
        guard let self, !Task.isCancelled else { return }
        guard !self.shown.contains(id), let tab = self.runtime.anyTab(withID: id) else { continue }
        let watches = self.watches(tab).filter { $0.rule != nil }
        guard let reading = await self.reading(of: tab, watches, fresh: true) else { continue }
        self.note(reading, on: tab, watches, settled: self.looks[id] == nil)
      }
      await self?.sleep(Self.readEvery)
      guard let self, !Task.isCancelled else { return }
      self.round = nil
      if self.roundAgain {
        self.roundAgain = false
        self.personMoved()
      }
    }
  }

  /// Reads the pages a rule tells about, those the person isn't looking at, for as long as there are any.
  private func keepTelling() {
    guard telling == nil, !pagesToTell().isEmpty else { return }
    telling = Task { [weak self] in
      while !Task.isCancelled {
        await self?.sleep(Self.tellEvery)
        guard let self, !Task.isCancelled else { return }
        let waiting = self.pagesToTell()
        guard !waiting.isEmpty else { break }
        for id in waiting.prefix(Self.mostRead) {
          // Being read as it loads, or in front of them.
          guard self.looks[id] == nil, !self.isLookedAt(id), let tab = self.runtime.anyTab(withID: id) else { continue }
          let watches = self.watches(tab).filter { self.mayTell($0, on: tab) }
          self.readings += 1
          self.pages[id]?.readAt = self.readings
          guard let reading = await self.reading(of: tab, watches, fresh: true) else { continue }
          self.note(reading, on: tab, watches, settled: true)
        }
      }
      self?.telling = nil
    }
  }

  /// A pull request's change is told of once: after that there's nothing left to read or ask for.
  private func mayTell(_ watch: Watch, on tab: BrowserTab) -> Bool {
    guard watch.tells else { return false }
    guard Self.isForGood(watch, on: tab), let seen = pages[tab.id]?.seen[watch.trigger], seen.thing == watch.thing else { return true }
    return !seen.told
  }

  /// A page asked about can go on showing how it was, so that says nothing of a change back.
  private static func isForGood(_ watch: Watch, on tab: BrowserTab) -> Bool {
    watch.trigger.had != nil && FreshLook.at(tab.url, for: watch.trigger) != nil
  }

  /// Its browser when the page can be read: loaded, and never an incognito one, or a favorite while incognito is in front.
  private func readable(_ tab: BrowserTab) -> (any BrowserHandle)? {
    guard !tab.liveState.pendingDeletion, !tab.liveState.isDiscarded, !runtime.dewAgentIsOff(on: tab) else { return nil }
    return runtime.browser(for: tab)
  }

  private func isLookedAt(_ id: UUID) -> Bool { shown.contains(id) && inFront() }

  /// The loaded pages a rule tells about, those read longest ago first.
  private func pagesToTell() -> [UUID] {
    pages.filter { _, page in
      guard let tab = page.tab, readable(tab) != nil else { return false }
      return watches(tab).contains { mayTell($0, on: tab) }
    }.sorted { ($0.value.readAt, $0.key.uuidString) < ($1.value.readAt, $1.key.uuidString) }.map(\.key)
  }

  /// The pages last used of those with something still to tell.
  private func keepAwake() {
    let waiting = pages.compactMap { _, page -> BrowserTab? in
      guard let tab = page.tab, readable(tab) != nil,
            watches(tab).contains(where: { $0.tells && page.seen[$0.trigger].map { $0.told || $0.now } != true }) else { return nil }
      return tab
    }
    awake = Set(waiting.sorted { ($0.lastAccessed ?? .distantPast) > ($1.lastAccessed ?? .distantPast) }.prefix(Self.mostAwake).map(\.id))
  }

  /// Pages out of sight that a rule would act on once they have what it waits for, and could now.
  private func waitingInBackground() -> [UUID] {
    Array(pages.lazy.compactMap { id, page -> UUID? in
      guard !self.shown.contains(id), let tab = page.tab, self.readable(tab) != nil, self.watches(tab).contains(where: { watch in
        guard watch.rule != nil, let seen = page.seen[watch.trigger], seen.thing == watch.thing, !seen.now else { return false }
        if watch.tells { return !seen.told }
        return seen.shown && (watch.trigger.had == nil || seen.before) && self.mayAct(tab, watch)
      }) else { return nil }
      return id
    }.prefix(Self.mostRead))
  }

  /// Reads the page, and again shortly while nothing a rule looks for is there yet.
  /// `leaving`: the person just had it in front of them.
  public func look(at id: UUID, leaving: Bool = false) {
    let wasLoading = looks[id] != nil
    looks.removeValue(forKey: id)?.cancel()
    guard let tab = runtime.anyTab(withID: id) else {
      forget(id)
      return
    }
    dropStaleNeeds()
    let watches = watches(tab)
    if let was = kept[id], was != tab.url, !watches.contains(where: { $0.trigger.thing(was) == $0.thing }) { kept[id] = nil }
    guard !watches.isEmpty else {
      pages[id] = nil
      cancelTimer(id)
      return
    }
    guard !runtime.dewAgentIsOff(on: tab) else {
      if runtime.isPrivate(tab) { pages[id] = nil }
      cancelTimer(id)
      return
    }
    looks[id] = Task { [weak self, weak tab] in
      for wait in [.zero] + Self.retries {
        if wait > .zero { await self?.sleep(wait) }
        guard !Task.isCancelled, let self, let tab else { return }
        guard let reading = await self.reading(of: tab, watches), !Task.isCancelled else { continue }
        self.note(reading, on: tab, watches, leaving: leaving, saw: leaving && wait == .zero, settled: leaving && !wasLoading || wait == Self.retries.last)
        if reading.answers.contains(where: { $0.had || $0.has }) { break }
      }
      guard !Task.isCancelled else { return }
      self?.looks[id] = nil
      self?.keepTelling()
    }
  }

  /// The page is gone from the engine: what was seen on it stays (it may only sleep), its waits don't.
  public func browserGone(_ id: UUID) {
    looks.removeValue(forKey: id)?.cancel()
    cancelTimer(id)
    pages = pages.filter { $0.value.tab != nil }
    if needs.all.contains(where: { $0.tab?.liveState.pendingDeletion ?? true }) {
      needs.all.removeAll { $0.tab?.liveState.pendingDeletion ?? true }
    }
  }

  private func forget(_ id: UUID) {
    pages[id] = nil
    kept[id] = nil
    moved[id] = nil
    cancelTimer(id)
  }

  private func cancelTimer(_ id: UUID) { timers.removeValue(forKey: id)?.task.cancel() }

  /// nil when the page changed while it was read: another document, thing, browser or account, or it went incognito.
  private func reading(of tab: BrowserTab, _ watches: [Watch], fresh: Bool = false) async -> PageReading? {
    guard !watches.isEmpty, let browser = readable(tab) else { return nil }
    let generation = tab.liveState.documentGeneration, profile = browser.profile
    let questions = watches.map { watch in
      // A rule that tells of what a page has goes by the page alone: it may still show how it was, and would tell again.
      PageQuestion(watch.trigger, fresh: fresh && !(watch.tells && watch.trigger.had == nil) ? FreshLook.at(tab.url, for: watch.trigger) : nil)
    }
    guard let reading = await read(browser, questions), reading.answers.count == watches.count,
          readable(tab) === browser, browser.profile == profile, tab.liveState.documentGeneration == generation,
          watches.allSatisfy({ $0.trigger.thing(tab.url) == $0.thing }) else { return nil }
    return reading
  }

  /// `leaving`: the person had it in front of them; `saw`: until just now, so what it says they saw. What comes after is news.
  /// `settled`: the page is done loading, so what isn't there isn't still coming.
  private func note(_ reading: PageReading, on tab: BrowserTab, _ watches: [Watch], leaving: Bool = false, saw: Bool = false, settled: Bool = false) {
    let profile = runtime.expectedProfile(for: tab), isShown = leaving || shown.contains(tab.id)
    let looking = saw || isLookedAt(tab.id), current = self.watches(tab)
    var page = pages[tab.id] ?? Page(tab: tab), news: [Watch] = [], over: Set<UUID> = []
    // A rule may have changed, or gone, while the page was read.
    for (watch, answer) in zip(watches, reading.answers) where current.contains(watch) {
      var seen = page.seen[watch.trigger] ?? Seen(thing: watch.thing, profile: profile)
      if seen.thing != watch.thing || seen.profile != profile { seen = Seen(thing: watch.thing, profile: profile) }
      if isShown { seen.shown = true }
      if watch.trigger.had == nil {
        seen.now = answer.has
      } else {
        // Both at once says nothing.
        if answer.had, !answer.has {
          seen.before = true
          if seen.now, settled, !Self.isForGood(watch, on: tab) {
            // Back to how it was: the next change is news again.
            seen.now = false
            seen.told = false
            if watch.tells, let rule = watch.rule { over.insert(rule.id) }
          }
        }
        if answer.has, !answer.had, seen.before { seen.now = true }
      }
      if watch.tells, let rule = watch.rule {
        if watch.trigger.had == nil, settled, !answer.has {
          // Gone again: the next time is news again.
          seen.lacked = true
          seen.told = false
          over.insert(rule.id)
        } else if answer.has, seen.now, !seen.told, watch.trigger.had != nil || seen.lacked {
          seen.told = true
          if !looking { news.append(watch) }
        }
      }
      if looking, seen.now { seen.told = true }
      page.seen[watch.trigger] = seen
    }
    pages[tab.id] = page
    if !over.isEmpty, needs.all.contains(where: { $0.tab === tab && over.contains($0.rule) }) {
      needs.all.removeAll { $0.tab === tab && over.contains($0.rule) }
    }
    if watches.contains(where: \.tells) { keepAwake() }
    // One card for a page, whatever rules it met: the newest.
    if let watch = news.last, let rule = watch.rule {
      let need = PageNeed(rule: rule.id, tab: tab, trigger: watch.trigger, thing: watch.thing)
      needs.all.removeAll { $0.tab === tab }
      needs.all.append(need)
      onNeed?(need)
    }
    actSoon(tab)
  }

  /// The first rule whose time has come on this page.
  private func due(_ tab: BrowserTab) -> Watch? {
    watches(tab).first { watch in
      guard watch.rule?.action.seconds != nil, let seen = pages[tab.id]?.seen[watch.trigger], seen.thing == watch.thing else { return false }
      // "After you leave it": a page nobody has looked at yet was opened to be read.
      return seen.now && seen.shown && mayAct(tab, watch)
    }
  }

  private func actSoon(_ tab: BrowserTab) {
    let id = tab.id
    guard timers[id] == nil, let watch = due(tab), let rule = watch.rule, let seconds = rule.action.seconds else { return }
    timers[id] = (Task { [weak self, weak tab] in
      await self?.sleep(.seconds(seconds))
      guard !Task.isCancelled, let self, let tab else { return }
      // Read again now: what's typed in it, and whether it still has what the rule waits for, may have changed.
      let reading = self.mayAct(tab, watch) ? await self.reading(of: tab, [watch], fresh: true) : nil
      guard !Task.isCancelled else { return }
      // Until it's over, a new look at the page doesn't start another; canceled, the wait may be a newer one's already.
      defer { if !Task.isCancelled { self.timers[id] = nil } }
      guard let reading, let answer = reading.answers.first, answer.has, watch.trigger.had == nil || !answer.had, !reading.hasDraft,
            !(reading.hasFields && self.runtime.wasTypedIn(tab)),
            self.saw(watch.trigger, on: tab), self.mayAct(tab, watch), let browser = self.runtime.browser(for: tab) else { return }
      // The page's own say last (some always have a handler, which asks only when something would be lost). The person
      // may have come back while it answered.
      let leaves = await self.runtime.pagesAsked.leavesQuietly(browser)
      guard leaves, !Task.isCancelled, !self.shown.contains(id), self.runtime.browser(for: tab) === browser,
            self.due(tab) == watch else { return }
      if case .moveAfterLeaving(_, let place) = rule.action { self.move(tab, watch, rule: rule.id, to: place) } else { self.close(tab, watch) }
    }, watch)
  }

  /// Never one the person sees, pinned, uses (a call, a download, sound), or that would take other pages with it.
  private func mayAct(_ tab: BrowserTab, _ watch: Watch) -> Bool {
    guard let workspace = tab.workspace, !shown.contains(tab.id), !tab.liveState.pendingDeletion,
          kept[tab.id].flatMap({ watch.trigger.thing($0) }) != watch.thing,
          !tab.pinned, !tab.isFavorite, !runtime.isPrivate(tab), !runtime.dewAgentIsOff(on: tab), tab.childTabs.isEmpty,
          workspace.attachedSide(of: tab) == nil, workspace.attachedMain(of: tab) == nil,
          runtime.finishedPageKeepReason(tab) == nil else { return false }
    guard let rule = watch.rule, case .moveAfterLeaving(_, let place) = rule.action else { return true }
    return moved[tab.id]?.contains(Moved(rule: rule.id, thing: watch.thing)) != true && actions.ruleWorkspace(place, for: tab) != nil
      && !actions.isFiled(tab, at: place)
  }

  private func move(_ tab: BrowserTab, _ watch: Watch, rule: UUID, to place: RulePlace) {
    let id = tab.id
    guard let back = actions.file(tab, at: place) else { return }
    moved[id, default: []].insert(Moved(rule: rule, thing: watch.thing))
    let words = [place.folder.map { "“\($0)”" }, place.workspaceID == nil ? nil : tab.workspace?.titleWithIcon()].compactMap { $0 }.joined(separator: " in ")
    actions.fx.present(toast: ActionToast(title: "Page moved to \(words)", subtitle: TweakWords.reason(watch.trigger, page: tab.titleForTabRow),
                                          icon: place.folder == nil ? "arrow.right.circle" : "folder", sentiment: .positive, primary: !tab.displayInSideView, actionTitle: "Undo") { back() })
  }

  private func close(_ tab: BrowserTab, _ watch: Watch) {
    let id = tab.id, close = UUID(), url = tab.url
    guard actions.removeTab(tab, userInitiated: false, canUndo: true, freesPinned: false) else { return }
    pages[id] = nil
    needs.all.removeAll { $0.tab === tab }
    kept[id] = url
    closes[id] = close
    actions.fx.present(toast: ActionToast(title: "Page marked as done", subtitle: TweakWords.reason(watch.trigger, page: tab.titleForTabRow),
                                          icon: "checkmark.circle", sentiment: .positive, primary: !tab.displayInSideView,
                                          actionTitle: "Undo") { [weak self, weak tab] in
      guard let self, let tab, self.closes[id] == close else { return }
      self.closes[id] = nil
      self.actions.restoreClosedPage(tab)
    })
  }

  /// Every trigger that's about this page: the rules that are on, in order, then those only offered.
  private func watches(_ tab: BrowserTab) -> [Watch] {
    func watch(_ recipe: TweakRecipe, id: UUID?) -> Watch? {
      guard let trigger = recipe.trigger, let thing = recipe.thing(on: tab), let action = recipe.ruleAction else { return nil }
      return Watch(trigger: trigger, thing: thing, rule: id.map { .init(id: $0, action: action) })
    }
    let on = library.activeTweaks.compactMap { watch($0.recipe, id: $0.id) }
    return on + offered().compactMap { watch($0, id: nil) }.filter { offer in !on.contains { $0.trigger == offer.trigger } }
  }
}
