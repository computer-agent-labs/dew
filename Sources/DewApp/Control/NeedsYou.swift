import AppKit
import DewCore
import Observation
import UserNotifications

/// What an agent needs from the person while they can't see where it asks: a card at the top right saying the agent
/// doing a task needs them, with the choice of going to it or answering there. One list for the app: a running job's
/// unseen page's question, held for the person instead of turned down, and the asks of chats that aren't on screen (an
/// outside agent's Dew ask and its own prompt, Dew Agent's question, `dew ask-human`). The cards show at the top right of
/// one window (`NeedsYouCornerView`); while one can, no macOS notification goes up for them.
@MainActor
@Observable
final class NeedsYou {
  /// A window the cards can show in: a browser window, or a mini-window (by its page).
  enum Host: Hashable {
    case window(ObjectIdentifier)
    case miniWindow(UUID)
  }

  enum Kind: String, Sendable {
    /// A running job's unseen page's question, held (`held`).
    case heldPage
    /// An outside agent's Dew ask in its chat in Agents.
    case agentAsk
    /// An outside agent's own prompt ("Approve this in Claude Code?").
    case prompt
    /// Dew Agent's question in a chat (a card that needs a reply).
    case chatAsk
    /// `dew ask-human` on a page.
    case askHuman
  }

  /// The page questions a running job's unseen page holds for the person. Each is on only once an E2E shows the
  /// engine keeps it open while it's held (`DewAgentTests`, the hidden pages' test); the rest are turned down as
  /// before (`AppEffects.turnedDownForJob`).
  enum HeldKind: String, CaseIterable, Sendable {
    case sitePermission, camera, openApp, fileAccess
  }

  static var heldKinds: Set<HeldKind> = [.sitePermission, .camera]

  /// One card.
  struct Entry: Identifiable, Equatable {
    let id: String
    let kind: Kind
    /// When it first came up (newest on top); a held ask keeps its own across moves.
    let created: Date
    /// Who needs the person ("Dew Agent", "Claude Code").
    var agent: String
    /// The task or chat it's for, when known.
    var task: String?
    /// What it needs ("kayak.com wants your location").
    var need: String
    /// The asking page's site, for its icon (a page's question).
    var site: URL?
    var tabID: UUID?
    var thread: UUID?
    /// An outside agent's Dew ask (`AgentAsk.id`), drawn with its own controls.
    var ask: UUID?
    /// A held page question (its `ModalPresenter.Modal.id` in `held`).
    var modalID: String?

    var title: String { "\(agent) needs you" }
    var line: String { [task, need].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ") }
  }

  /// A value from an ask's own source that a card is drawn from (a T3 Code thread's box), compared as itself, so a
  /// change in it draws the card again.
  struct SourceValue: Equatable {
    let value: Any
    private let same: (Any) -> Bool

    init<T: Equatable>(_ value: T) {
      self.value = value
      same = { ($0 as? T) == value }
    }

    static func == (a: Self, b: Self) -> Bool { a.same(b.value) }
  }

  /// A chat ask's own answers: whether its answer surface is on screen (then its card goes), and Go to it.
  struct Reach {
    var isOnScreen: @MainActor () -> Bool
    var goTo: @MainActor () -> Void
  }

  /// A held page question's facts, kept while it moves between `held` and a window's questions.
  final class Held {
    let modalID: String
    let tabID: UUID
    let jobID: UUID
    let created: Date
    let site: String
    /// What it asked, for the worker and the card ("asked for your location").
    let asked: String
    /// What it wants ("your location").
    let wants: String
    var task: String?
    /// Settled by Dew (navigation, close, Stop, the job ending, `dew dialog dismiss`): the worker isn't told an answer.
    var automatic = false
    var notification: String?

    init(modalID: String, tabID: UUID, jobID: UUID, site: String, wants: String, task: String?) {
      self.modalID = modalID
      self.tabID = tabID
      self.jobID = jobID
      self.created = Date()
      self.site = site
      self.wants = wants
      self.asked = wants.hasPrefix("your") ? "asked for \(wants)" : "asked \(wants)"
      self.task = task
    }
  }

  @ObservationIgnored weak var services: AppServices?

  /// The held page questions: no window draws this presenter; each moves into its page's window when that page comes
  /// on screen (`reveal`), and back when it leaves before an answer (`holdQuestions(of:from:)`).
  let held = ModalPresenter()
  @ObservationIgnored private var heldInfo: [String: Held] = [:]

  /// When each chat ask was first seen (newest on top; a card keeps its place while its ask lives).
  @ObservationIgnored private var firstSeen: [String: Date] = [:]
  /// Cards the person closed with ✕: hidden until their ask settles; the ask, its chat card and ✋ stay.
  private(set) var closedByPerson: Set<String> = []

  /// The window showing the cards now; nil while Dew isn't active, or no window can.
  private(set) var host: Host?
  /// Moves whenever what's on screen may have changed (a window minimised, a Space, Dew hidden): the cards read it, so
  /// they're worked out again.
  private(set) var revision = 0

  /// The windows' corner layers (`NeedsYouCornerLayer`): a control in one holding the keyboard is a card's.
  @ObservationIgnored let cornerLayers = NSHashTable<NSView>.weakObjects()

  /// Each window's card frames, in its window's top-left coordinates (`dew ui` input landing there is refused).
  @ObservationIgnored var cardFrames: [Host: [CGRect]] = [:]

  /// The look renderer's cards (E2E, `ui/needs-you look`): drawn as the live ones are, newest first, with nothing behind
  /// them but what `lookAsks` gives their controls; empty in use.
  var lookCards: [Entry] = []
  /// An agent's ask a look card draws its controls from (by the card's id).
  @ObservationIgnored var lookAsks: [String: AgentAsk] = [:]

  /// The notification decisions made (E2E: "card, no notification"), newest last: the ask and whether one went up.
  @ObservationIgnored private(set) var gateLog: [(id: String, posts: Bool)] = []

  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  /// The chats' asks being watched (`watchAsks`): a new one mounts its window's corner layer and picks the host.
  @ObservationIgnored private var watchingAsks = false
  @ObservationIgnored private var refreshQueued = false

  // MARK: Setting up

  func start(services: AppServices) {
    self.services = services
    guard observers.isEmpty else { return }
    refreshSoon()
    let center = NotificationCenter.default
    let names: [Notification.Name] = [
      NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
      NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
      NSApplication.didHideNotification, NSApplication.didUnhideNotification,
    ]
    for name in names {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshSoon() }
      })
    }
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshSoon() }
    })
  }

  // MARK: Which window

  /// The key browser window (a main window or a mini-window), else the frontmost on-screen main window, while Dew is
  /// active; never one showing the sign-in card or setup.
  func pickHost() -> Host? {
    guard NSApp != nil, NSApp.isActive, !NSApp.isHidden, let services, let windows = services.windows else { return nil }
    func eligible(_ app: AppState) -> Bool {
      !app.isClosed && !app.requiresSignIn && app.onboarding == nil && Self.isOnScreen(app, in: windows)
    }
    func main(of window: NSWindow) -> AppState? { windows.open.first { windows.controller(of: $0)?.window === window } }
    if let key = NSApp.keyWindow {
      if let tabID = services.miniWindows.tabID(for: key), Self.isOnScreen(key) { return .miniWindow(tabID) }
      if let app = main(of: key), eligible(app) { return .window(ObjectIdentifier(app)) }
    }
    for window in NSApp.orderedWindows {
      if let app = main(of: window), eligible(app) { return .window(ObjectIdentifier(app)) }
    }
    return nil
  }

  /// The chat's on-screen rule for any of Dew's windows (a mini-window's included).
  static func isOnScreen(_ window: NSWindow) -> Bool {
    !NSApp.isHidden && window.isVisible && !window.isMiniaturized && (window.isOnActiveSpace || TestLaunch.keepsOwnDesktop)
  }

  /// `isOnScreen` for a browser window.
  static func isOnScreen(_ app: AppState, in windows: BrowserWindows) -> Bool {
    windows.controller(of: app)?.window.map { isOnScreen($0) } ?? false
  }

  func host(of app: AppState) -> Host { .window(ObjectIdentifier(app)) }

  /// The browser window a host is, if it is one.
  func window(of host: Host) -> AppState? {
    guard case .window(let id) = host else { return nil }
    return services?.windows?.open.first { ObjectIdentifier($0) == id }
  }

  /// A card can show now: Dew is active and a window can show it. Then no notification goes up for that ask.
  var canShowCards: Bool { pickHost() != nil }

  /// The gate every needs-you notification goes through: false while a card can show it. Recorded for tests.
  func notifies(_ id: String) -> Bool {
    let posts = !canShowCards
    gateLog.append((id, posts))
    if gateLog.count > 50 { gateLog.removeFirst(gateLog.count - 50) }
    return posts
  }

  // MARK: The cards

  var entries: [Entry] { heldEntries + liveAsks().map(\.entry) }

  private var heldEntries: [Entry] {
    held.all.compactMap { modal in
      guard let info = heldInfo[modal.id] else { return nil }
      return Entry(id: Self.heldEntryID(modal.id), kind: .heldPage, created: info.created, agent: "Dew Agent", task: info.task,
                   need: "\(info.site) wants \(info.wants)", site: (heldTab(info)?.url), tabID: info.tabID, modalID: modal.id)
    }
  }

  static func heldEntryID(_ modalID: String) -> String { "held.\(modalID)" }

  /// The cards `host` shows, newest first: none in another window, none whose answer surface is on screen, none the
  /// person closed.
  func cards(for host: Host) -> [Entry] {
    _ = revision
    guard host == self.host else { return [] }
    let asks = liveAsks().filter { !$0.reach.isOnScreen() }.map(\.entry)
    return (heldEntries + asks + lookCards).filter { !closedByPerson.contains($0.id) }.sorted { $0.created > $1.created }
  }

  /// The chats' asks, read from where each lives now, with where each is answered: an outside agent's Dew ask in its
  /// chat and its own prompt, Dew Agent's question in a chat, an agent's question on a page (`dew ask-human`, Dew Agent's
  /// on a page). A card shows while its ask lives and its answer surface isn't on screen.
  private func liveAsks() -> [(entry: Entry, reach: Reach)] {
    guard let services, let windows = services.windows, let app = windows.active ?? windows.open.first else { return [] }
    var asks: [(entry: Entry, reach: Reach)] = []
    func seen(_ id: String) -> Date {
      if let date = firstSeen[id] { return date }
      let now = Date()
      firstSeen[id] = now
      return now
    }
    // The agents' asks: an outside agent's Dew ask and its own prompt, Dew Agent's question and its held step, a T3
    // Code thread, another Mac's ask (`NeedsYouAgentExtras`).
    asks += AppExtras.needsYouAgents?.liveAsks(self, app: app, services: services, seen: seen) ?? []
    // An agent's question on a page (`dew ask-human`, Dew Agent's notice).
    asks += pageAsks(app: app, services: services, seen: seen)
    return asks
  }

  /// An agent's question on a page in the cards (`dew ask-human`): the questions live now, with where each is answered
  /// (`liveAsks`); not `dew dialog ask`'s, whose page question is its own card.
  func pageAsks(app: AppState, services: AppServices, seen: (String) -> Date) -> [(entry: Entry, reach: Reach)] {
    AgentPresence.shared.questions.values.filter { !$0.forPrompt }.map { question in
      let id = "askHuman.\(question.id.uuidString)"
      return (Entry(id: id, kind: .askHuman, created: seen(id), agent: question.label,
                    task: answeringThread(question, in: app).flatMap { services.library.agentThread($0)?.title },
                    need: question.message, tabID: question.tabID),
              Reach(isOnScreen: { [weak self] in self?.pageAskOnScreen(question, in: app) ?? true },
                    goTo: { [weak self] in self?.revealPageAsk(question, in: app) }))
    }
  }

  /// The chat in Agents that can answer `question`, in Dew's own build.
  func answeringThread(_ question: AgentPresence.Question, in app: AppState) -> UUID? {
    AppExtras.needsYouAgents?.answeringThread(question, app: app)
  }

  /// A page question's answer surface is on screen (a covered window counts): its page's banner in a window's
  /// pane the person can see (a mini-window draws none), or the question in the chat that can answer it.
  func pageAskOnScreen(_ question: AgentPresence.Question, in app: AppState) -> Bool {
    pageAskOnScreen(question.tabID, thread: answeringThread(question, in: app), in: app)
  }

  /// `pageAskOnScreen` for a question being put (`dew ask-human`, before it's open): `thread` holds its row.
  func pageAskOnScreen(_ tabID: UUID, thread: UUID?, in app: AppState) -> Bool {
    guard let windows = services?.windows, let tab = services?.library.tab(withID: tabID) else { return true }
    if tab.liveState.miniWindowID == nil, windows.open.contains(where: { window in
      !window.isClosed && (window.displayedPrimaryTab === tab || window.displayedSecondaryTab === tab)
        && Self.isOnScreen(window, in: windows)
    }) {
      return true
    }
    return thread.map { AppExtras.needsYouAgents?.chatIsOnScreen($0, app: app) ?? false } ?? false
  }

  /// A page question's Go to it: the chat in Agents that can answer it, else its page selected in its window; a page
  /// in a mini-window goes back to the main window first, where its banner is drawn.
  private func revealPageAsk(_ question: AgentPresence.Question, in app: AppState) {
    if let thread = answeringThread(question, in: app), app.actions.openAgentThreadChat(thread) {
      services?.windows?.showActiveWindow()
      NSApp.activate()
      return
    }
    if let tab = services?.library.tab(withID: question.tabID), services?.miniWindows.isOpen(tab) == true { app.effects.returnFromMiniWindow(tab) }
    AgentPresence.shared.showPage?(question.tabID)
    question.opensChat?(nil)
  }

  /// The held page question a card answers, while it's still held.
  func heldModal(_ entry: Entry) -> ModalPresenter.Modal? {
    guard let id = entry.modalID else { return nil }
    return held.all.first { $0.id == id }
  }

  /// What another agent's input hears when it presses a card's answer (as on a page's question, `AgentPresence`).
  static let onlyYouAnswer = "Only you can answer this."

  /// ✕ on a chat ask's card: hidden until it settles; nothing is answered.
  func closeCard(_ id: String) {
    if AgentInput.refuse(Self.onlyYouAnswer) { return }
    closedByPerson.insert(id)
  }

  /// Go to it on a card: where that ask is answered. A held question's: its page beside its chat, or its window back.
  func goTo(_ entry: Entry) {
    if AgentInput.refuse(Self.onlyYouAnswer) { return }
    if let modalID = entry.modalID { return goToHeld(modalID) }
    liveAsks().first { $0.entry.id == entry.id }?.reach.goTo()
    refreshSoon()
  }

  // MARK: Held page questions

  /// The held kind of a page question, whether or not it's on.
  static func heldKind(_ modal: ModalPresenter.Modal) -> HeldKind? {
    switch modal {
    case .permission: return .sitePermission
    case .mediaCapture(let request, _, _): return PromptCopy.isScreenShare(request.kinds) ? nil : .camera
    case .externalProtocol: return .openApp
    case .fileAccess(let question): return question.kind == .access ? .fileAccess : nil
    default: return nil
    }
  }

  static func holds(_ modal: ModalPresenter.Modal) -> Bool { heldKind(modal).map(heldKinds.contains) ?? false }

  /// A running job's unseen page asks something it holds: held for the person instead of turned down, its worker
  /// told once. False: not held (the caller turns it down or shows it).
  func hold(_ modal: ModalPresenter.Modal, for tab: BrowserTab) -> Bool {
    guard Self.holds(modal), let jobs = AppExtras.needsYouAgents, let services,
          let job = jobs.runningJobID(of: tab, services: services), jobs.isUnseenJobPage(tab, services: services),
          let wants = modal.promptWants ?? Self.openAppWants(modal) else { return false }
    let site = tab.url?.host(percentEncoded: false) ?? "The page"
    let info = Held(modalID: modal.id, tabID: tab.id, jobID: job, site: site, wants: wants, task: jobs.jobTask(of: tab, services: services))
    heldInfo[modal.id] = info
    held.present(modal, for: tab.id)
    watch(modal, info)
    jobs.tellWorker(of: tab, "\(site) \(info.asked); Dew asked the person. Carry on; you'll hear the answer.", services: services)
    if notifies(Self.heldEntryID(modal.id)) { post(info) }
    refresh()
    return true
  }

  static func openAppWants(_ modal: ModalPresenter.Modal) -> String? {
    guard case .externalProtocol = modal else { return nil }
    return "to open another app"
  }

  private func heldTab(_ info: Held) -> BrowserTab? { services?.library.tab(withID: info.tabID) }

  /// The person's answer, once, to the worker if its job still runs; an automatic ending tells it nothing.
  private func watch(_ modal: ModalPresenter.Modal, _ info: Held) {
    let id = modal.id
    modal.watchedPrompt?.whenAnswered { [weak self] outcome in
      guard let self, let info = self.heldInfo.removeValue(forKey: id) else { return }
      self.removeNotification(info)
      self.held.remove(id: id)
      self.revision += 1
      guard !info.automatic, let tab = self.heldTab(info), let services = self.services else { return }
      let said: String
      switch outcome {
      case .allowed: said = "allowed it"
      case .denied: said = "didn't allow it"
      case .closed: said = "closed it without allowing it"
      }
      AppExtras.needsYouAgents?.tellWorker(of: tab, "\(info.site) \(info.asked): the person \(said).", services: services)
    }
  }

  /// Every presenter a page question can be in now: the held one, each window's, each mini-window's.
  private var presenters: [ModalPresenter] {
    guard let services else { return [held] }
    let windows = services.windows?.open.filter { !$0.isClosed }.map(\.modals) ?? []
    return [held] + windows + services.miniWindows.tabs.compactMap { services.miniWindows.modals(for: $0.id) }
  }

  /// The questions a held question's page asked, in whichever presenter they are now (`automatic`: Dew's own ending).
  private func settleHeld(where matches: (Held) -> Bool) {
    for presenter in presenters {
      for modal in presenter.all {
        guard let info = heldInfo[modal.id], matches(info) else { continue }
        settleAutomatically(modal, from: presenter)
      }
    }
  }

  /// Dew's own ending of a held question: the safe answer, a site permission's through `dismissUnseen`, which
  /// never counts toward Chromium's block of the site.
  func settleAutomatically(_ modal: ModalPresenter.Modal, from presenter: ModalPresenter) {
    let info = heldInfo[modal.id]
    info?.automatic = true
    presenter.remove(id: modal.id)
    switch modal {
    case .permission(let request, _): request.dismissUnseen()
    case .mediaCapture(let request, _, _): request.respond(allowed: [], remember: false)
    case .externalProtocol(let request): request.respond(open: false, remember: false)
    case .fileAccess(let question): question.respond(.dismiss)
    default: ModalPresenter.answerDefault(modal)
    }
    if let info, heldInfo.removeValue(forKey: modal.id) != nil { removeNotification(info) }
    revision += 1
  }

  /// The page navigated or closed (`AppEffects.pageQuestionsEnded`): its held questions end, wherever they are.
  func pageEnded(_ tabID: UUID) {
    settleHeld { $0.tabID == tabID }
  }

  /// Stop, or the job ending, at once: its held questions end, in every window.
  func jobEnded(_ jobID: UUID) {
    settleHeld { $0.jobID == jobID }
  }

  /// A held question's Go to it: its page's window back from the Dock, or its page beside its worker's chat; the
  /// question then moves into that window (`reveal`).
  private func goToHeld(_ modalID: String) {
    guard let info = heldInfo[modalID], let services, let tab = heldTab(info) else { return }
    if let window = services.windows?.open.first(where: { !$0.isClosed && ($0.displayedPrimaryTab === tab || $0.displayedSecondaryTab === tab) }),
       let ns = services.windows?.controller(of: window)?.window, ns.isMiniaturized {
      ns.deminiaturize(nil)
      ns.makeKeyAndOrderFront(nil)
    } else if let mini = services.miniWindows.window(for: tab.id) {
      if mini.isMiniaturized { mini.deminiaturize(nil) }
      mini.makeKeyAndOrderFront(nil)
    } else {
      services.windows?.showActiveWindow()
      // Its worker's chat in the hub's middle, the page beside it (as a click on the page's row in its folder does).
      if let owner = services.library.agentThread(owning: tab) { _ = services.actions.openAgentThreadChat(owner.id) }
      if !services.actions.showBesideThread(tab) { services.actions.goToTab(tab) }
      services.windows?.active?.refreshDisplayedTabs()
    }
    NSApp.activate()
    refreshSoon()
  }

  /// A held question is a card in `held` only (Go to it works by its id: a notification's click).
  func goToHeld(id modalID: String) { goToHeld(modalID) }

  /// The window a page shows in, on screen, and its questions: its mini-window, else a window's pane.
  private func shownPresenter(of tab: BrowserTab) -> ModalPresenter? {
    guard let services else { return nil }
    if let mini = services.miniWindows.window(for: tab.id) {
      return Self.isOnScreen(mini) ? services.miniWindows.modals(for: tab.id) : nil
    }
    guard let windows = services.windows else { return nil }
    return windows.open.first { window in
      !window.isClosed && !window.requiresSignIn && (window.displayedPrimaryTab === tab || window.displayedSecondaryTab === tab)
        && Self.isOnScreen(window, in: windows)
    }?.modals
  }

  /// Held questions whose page is on screen now go into that window as its page's card, at its top right.
  private func reveal() {
    for modal in held.all {
      guard let info = heldInfo[modal.id], let tab = heldTab(info), let presenter = shownPresenter(of: tab) else { continue }
      held.remove(id: modal.id)
      presenter.present(modal, for: info.tabID)
      removeNotification(info)
    }
  }

  /// The pages `tabIDs` left this window's panes (`AppState.refreshDisplayedTabs`, `holdLanded`): their questions of a
  /// held kind, of a running job's page, go back to the list unanswered, before the rest are answered.
  func holdQuestions(of tabIDs: Set<UUID>, from presenter: ModalPresenter) {
    guard !tabIDs.isEmpty, let jobs = AppExtras.needsYouAgents, let services else { return }
    for modal in presenter.all where Self.holds(modal) && presenter.isPageQuestion(modal) {
      guard let tabID = presenter.asker(of: modal), tabIDs.contains(tabID), let tab = services.library.tab(withID: tabID),
            let job = jobs.runningJobID(of: tab, services: services) else { continue }
      moveToHeld(modal, tab: tab, job: job, from: presenter)
    }
  }

  /// A window or mini-window off screen now (minimised, another Space, Dew hidden): its running jobs' pages' held-kind
  /// questions go back to the list, as at a pane leave.
  private func holdUnseen() {
    guard let services, let jobs = AppExtras.needsYouAgents else { return }
    for presenter in presenters where presenter !== held {
      for modal in presenter.all where Self.holds(modal) && presenter.isPageQuestion(modal) {
        guard let tabID = presenter.asker(of: modal), let tab = services.library.tab(withID: tabID),
              let job = jobs.runningJobID(of: tab, services: services),
              jobs.isUnseenJobPage(tab, services: services) else { continue }
        moveToHeld(modal, tab: tab, job: job, from: presenter)
      }
    }
  }

  private func moveToHeld(_ modal: ModalPresenter.Modal, tab: BrowserTab, job: UUID, from presenter: ModalPresenter) {
    presenter.remove(id: modal.id)
    if heldInfo[modal.id] == nil, let wants = modal.promptWants ?? Self.openAppWants(modal) {
      // Asked while its page showed: the worker wasn't told it was held, and isn't now; its answer still reaches it.
      let info = Held(modalID: modal.id, tabID: tab.id, jobID: job, site: tab.url?.host(percentEncoded: false) ?? "The page",
                      wants: wants, task: services.flatMap { AppExtras.needsYouAgents?.jobTask(of: tab, services: $0) })
      heldInfo[modal.id] = info
      watch(modal, info)
    }
    held.present(modal, for: tab.id)
  }

  /// `dew dialog dismiss` on a held question: automatic, so through `dismissUnseen`; never an allow.
  func dismissFromCommandLine(_ modal: ModalPresenter.Modal) {
    settleAutomatically(modal, from: held)
  }

  /// A held question's ✕ or an answer in its card: the person's own, as on its page. False: it isn't held any more
  /// (it moved into its page's window, or ended), so nothing is answered from the card (only once, through its owner).
  @discardableResult
  func answeredInCard(_ modal: ModalPresenter.Modal) -> Bool {
    guard held.owns(modal.id) else { return false }
    held.remove(id: modal.id)
    return true
  }

  // MARK: Keeping up with the screen

  /// A window's panes changed (`AppState.refreshDisplayedTabs`): worked out again when there's something to show.
  func panesChanged() {
    guard !held.all.isEmpty || !firstSeen.isEmpty else { return }
    refreshSoon()
  }

  /// A chat's ask that comes up or goes (read live, `liveAsks`) works the cards out again: nothing else says so.
  private func watchAsks() {
    guard !watchingAsks else { return }
    watchingAsks = true
    withObservationTracking {
      _ = liveAsks().map(\.entry.id)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.watchingAsks = false
        self?.refreshSoon()
      }
    }
  }

  /// Worked out again on the next turn (several window notifications arrive for one change).
  func refreshSoon() {
    guard !refreshQueued else { return }
    refreshQueued = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.refreshQueued = false
      self.refresh()
    }
  }

  /// What's on screen changed: the host again, held questions into the windows that show their pages now and out of
  /// those that don't, the chats' asks whose answer surface came on screen gone.
  func refresh() {
    watchAsks()
    revision += 1
    let picked = pickHost()
    if host != picked { host = picked }
    reveal()
    holdUnseen()
    // Facts of questions no presenter holds any more (the engine closed one) go.
    let live = Set(presenters.flatMap(\.all).map(\.id))
    for (id, info) in heldInfo where !live.contains(id) {
      heldInfo[id] = nil
      removeNotification(info)
    }
    // Asks that settled: their first-seen times and ✕ go.
    let liveIDs = Set(liveAsks().map(\.entry.id))
    firstSeen = firstSeen.filter { liveIDs.contains($0.key) }
    closedByPerson = closedByPerson.filter { liveIDs.contains($0) || $0.hasPrefix("held.") && heldInfo[String($0.dropFirst(5))] != nil }
    if let host, !cards(for: host).isEmpty, let window = window(of: host) { window.ensureOverlayLayer?(.corner) }
  }

  // MARK: Notifications

  nonisolated static let heldAskKey = "dewHeldAsk"

  /// "Dew Agent needs you", where notifications are already allowed (not dev or test launches); its click shows the question.
  private func post(_ info: Held) {
    guard (NSApp.delegate as? AppDelegate)?.options.isDevOrTestLaunch == false else { return }
    let id = "dew.held-ask.\(UUID().uuidString)"
    info.notification = id
    let body = [info.task, "\(info.site) wants \(info.wants)"].compactMap { $0 }.joined(separator: ": ")
    let modalID = info.modalID
    AgentNotifications.shared.install()
    Task { @MainActor [weak self] in
      let center = UNUserNotificationCenter.current()
      let status = await center.notificationSettings().authorizationStatus
      guard status == .authorized || status == .provisional, self?.heldInfo[modalID]?.notification == id else { return }
      let content = UNMutableNotificationContent()
      content.title = "Dew Agent needs you"
      content.body = body
      content.sound = .default
      content.userInfo = [Self.heldAskKey: modalID]
      try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
      // Settled while it went up: it comes down (a late post included).
      if self?.heldInfo[modalID]?.notification != id {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
      }
    }
  }

  private func removeNotification(_ info: Held) {
    guard let id = info.notification else { return }
    info.notification = nil
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
  }
}
