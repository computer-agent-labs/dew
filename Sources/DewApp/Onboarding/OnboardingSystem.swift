import AppKit
import Observation
import DewCore

/// The setup after sign-in, in the sign-in's card: bring your things over from
/// another browser, pick your apps (only when the import brought none), the look, the basics, the default browser and
/// the welcome card. `SetupView` draws it; this holds where it is and drives what each page sets: the import (an inline
/// `ImportFlow` run by `ImportSystem`), the applets, the colour scheme, the search engine, the password manager and ad
/// blocker, Dew Agent, the shortcut mode, the default browser and the Dock.
@MainActor
@Observable
final class OnboardingSystem {
  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored let store: OnboardingStateStore
  /// There while the walkthrough waits for Set Up with Dew (started from the welcome card): a relaunch before the setup
  /// settled starts the walkthrough then, so it isn't lost.
  @ObservationIgnored let walkthroughMarker: URL
  let model = OnboardingModel()
  /// Nil: no import page content (tests, a build without the importer): Start fresh only.
  @ObservationIgnored let importer: ImportSystem?
  /// The import pages' flow (inline: no modal, no alerts; problems shown on the page).
  let importFlow: ImportFlow?
  /// The window setup runs in: its library (the preview, the applets).
  @ObservationIgnored weak var app: AppState?

  // MARK: Import

  /// "More browsers" opened: every browser in a scrolling list.
  var showsAllSources = false
  /// "Start fresh": no import, Pick your apps next.
  private(set) var startedFresh = false
  /// An import landed before a relaunch (the flow's summary is gone with it): the preview keeps the user's library.
  private(set) var importLanded = false
  /// Pick your apps' place on the path as it was before a relaunch (nil: none kept).
  @ObservationIgnored private var keptShowsApps: Bool?
  @ObservationIgnored private var importPrepared = false
  /// Follows the flow while it imports, waits for a permission or shows a problem (`followImport`).
  @ObservationIgnored private var importFollower: Task<Void, Never>?

  // MARK: Apps

  /// Pick your apps' tiles: popular apps of the applet catalog, with their bundled icons.
  struct AppChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
  }

  static let appChoices: [AppChoice] = [
    AppChoice(id: "gmail", name: "Gmail", icon: "gmail"), AppChoice(id: "google calendar", name: "Calendar", icon: "calendar"),
    AppChoice(id: "slack", name: "Slack", icon: "slack"), AppChoice(id: "notion", name: "Notion", icon: "notion"),
    AppChoice(id: "figma", name: "Figma", icon: "figma"), AppChoice(id: "spotify", name: "Spotify", icon: "spotify"),
    AppChoice(id: "whatsapp", name: "WhatsApp", icon: "whatsapp"), AppChoice(id: "chatgpt", name: "ChatGPT", icon: "chatgpt"),
    AppChoice(id: "linear", name: "Linear", icon: "linear"), AppChoice(id: "github", name: "GitHub", icon: "github"),
    AppChoice(id: "youtube", name: "YouTube", icon: "youtube"), AppChoice(id: "discord", name: "Discord", icon: "discord"),
  ]

  /// Picked tiles, in the order picked.
  private(set) var pickedApps: [String] = []
  /// The applets setup added, by tile: going back and unpicking one takes it off again.
  @ObservationIgnored var addedApplets: [String: UUID] = [:]

  // MARK: Agents

  /// One row in Setup's Connect agents list: installed agents that write to the same config destination (e.g. the
  /// shared `~/.agents/skills` folder) are grouped into one selectable row so checkboxes always match what gets written.
  struct SetupAgentGroup: Identifiable, Equatable {
    var id: String
    var agents: [DewConnect.Agent]
    var installed: Bool
    var sharedDestination: Bool
  }

  /// Agents shown in Setup by default (detected ones bubble to the top; Claude Desktop and other desktop agents are
  /// appended automatically when installed on this Mac).
  static let setupAgents: [DewConnect.Agent] = [.claudeCode, .codex, .cursor, .gemini, .opencode]
  let agentConnect = DewConnectModel()
  private(set) var detectedAgents: Set<DewConnect.Agent> = []
  private(set) var selectedAgents: Set<DewConnect.Agent> = []
  private(set) var agentsLoaded = false
  /// Per-agent errors from the last Connect attempt on the Setup Agents step (empty when everything succeeded).
  private(set) var agentConnectErrors: [String] = []
  /// Tests & snapshots: detected agents to display without touching the Mac's real home or agent configs.
  @ObservationIgnored var agentsForSnapshots: Set<DewConnect.Agent>?

  /// Ordered agents for the Setup Agents step: installed on this Mac first, then the remaining supported agents.
  var orderedSetupAgents: [DewConnect.Agent] {
    var list = Self.setupAgents
    for extra in DewConnect.Agent.allCases where detectedAgents.contains(extra) && !list.contains(extra) {
      list.append(extra)
    }
    return list.filter { detectedAgents.contains($0) } + list.filter { !detectedAgents.contains($0) }
  }

  /// Setup rows grouped by destination for installed agents: reuses `DewConnectModel`'s resolved rows (which honour
  /// `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, etc.), plus any bundle-detected agent (such as Claude Desktop before its first
  /// launch) not yet listed in `agentConnect.rows`.
  var setupAgentGroups: [SetupAgentGroup] {
    let ordered = orderedSetupAgents
    var groups: [SetupAgentGroup] = []
    var covered = Set<DewConnect.Agent>()
    if agentsForSnapshots == nil, !agentConnect.rows.isEmpty {
      for row in agentConnect.rows {
        let active = ordered.filter { detectedAgents.contains($0) && row.agents.contains($0) && !covered.contains($0) }
        guard !active.isEmpty else { continue }
        for agent in active { covered.insert(agent) }
        groups.append(SetupAgentGroup(
          id: active.count > 1 ? row.id : active[0].rawValue,
          agents: active, installed: true, sharedDestination: active.count > 1))
      }
      for agent in ordered where detectedAgents.contains(agent) && !covered.contains(agent) {
        covered.insert(agent)
        groups.append(SetupAgentGroup(id: agent.rawValue, agents: [agent], installed: true, sharedDestination: false))
      }
    } else {
      let installedShared = ordered.filter { detectedAgents.contains($0) && $0.hasShell && $0 != .claudeCode }
      var emittedShared = false
      for agent in ordered where detectedAgents.contains(agent) {
        if agent.hasShell && agent != .claudeCode {
          if !emittedShared {
            emittedShared = true
            groups.append(SetupAgentGroup(
              id: installedShared.count > 1 ? "shared-skills" : agent.rawValue,
              agents: installedShared, installed: true, sharedDestination: installedShared.count > 1))
          }
        } else {
          groups.append(SetupAgentGroup(id: agent.rawValue, agents: [agent], installed: true, sharedDestination: false))
        }
      }
    }
    for agent in ordered where !detectedAgents.contains(agent) {
      groups.append(SetupAgentGroup(id: agent.rawValue, agents: [agent], installed: false, sharedDestination: false))
    }
    return groups
  }

  func loadAgentsIfNeeded() async {
    agentApplyEpoch &+= 1
    if let scripted = agentsForSnapshots {
      detectedAgents = scripted
      if !agentsLoaded {
        selectedAgents = scripted
        agentsLoaded = true
      }
      return
    }
    guard agentConnect.isAvailable else {
      agentsLoaded = true
      return
    }
    if agentConnect.machine == nil { await agentConnect.load() }
    var detected = Set(agentConnect.rows.flatMap(\.agents))
    // Claude Desktop's Application Support folder can linger after uninstall and may be absent before first launch,
    // so check the installed app bundle for Setup visibility.
    let claudeDesktopInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
    if claudeDesktopInstalled {
      detected.insert(.claudeDesktop)
    } else {
      detected.remove(.claudeDesktop)
    }
    detectedAgents = detected
    if !agentsLoaded {
      selectedAgents = detected
      agentsLoaded = true
    }
  }

  func toggleAgent(_ agent: DewConnect.Agent) {
    guard detectedAgents.contains(agent) else { return }
    let targetGroup = setupAgentGroups.first { $0.installed && $0.agents.contains(agent) }?.agents ?? [agent]
    toggleAgentGroup(targetGroup)
  }

  func toggleAgentGroup(_ agents: [DewConnect.Agent]) {
    let valid = agents.filter { detectedAgents.contains($0) }
    guard !valid.isEmpty else { return }
    agentApplyEpoch &+= 1
    agentConnectErrors = []
    pathWarningAcknowledged = false
    let allSelected = valid.allSatisfy { selectedAgents.contains($0) }
    if allSelected {
      for agent in valid { selectedAgents.remove(agent) }
    } else {
      for agent in valid { selectedAgents.insert(agent) }
    }
  }

  func skipAgents() {
    agentApplyEpoch &+= 1
    selectedAgents = []
    agentConnectErrors = []
    pathWarningAcknowledged = false
    model.advance()
  }

  private var pathWarningAcknowledged = false
  private var agentApplyEpoch = 0

  private func applySelectedAgents() async -> Bool {
    guard agentsLoaded else { return false }
    guard !selectedAgents.intersection(detectedAgents).isEmpty, agentsForSnapshots == nil,
          let dew = DewConnectModel.thisDew?() else {
      agentConnectErrors = []
      pathWarningAcknowledged = false
      return true
    }
    agentApplyEpoch &+= 1
    let epoch = agentApplyEpoch
    // Reload login-shell PATH and config state when retrying after an earlier error or PATH warning.
    if !agentConnectErrors.isEmpty {
      await agentConnect.load()
    }
    // Re-check page and apply epoch after awaiting: skipping, toggling, or navigating away/back invalidates this attempt.
    guard model.page == .agents, epoch == agentApplyEpoch else { return false }
    let chosen = selectedAgents.intersection(detectedAgents)
    guard !chosen.isEmpty else {
      agentConnectErrors = []
      pathWarningAcknowledged = false
      return true
    }
    guard let machine = agentConnect.machine else {
      agentConnectErrors = []
      pathWarningAcknowledged = false
      return true
    }
    let shellAgents = Array(chosen.filter(\.hasShell))
    let mcpAgents = Array(chosen.filter { !$0.hasShell })
    var plans: [(plan: DewConnect.Plan, isShell: Bool)] = []
    if !shellAgents.isEmpty {
      plans.append((DewConnect.plan(.init(agents: shellAgents, parts: [.command, .skill]), dew: dew, on: machine), true))
    }
    if !mcpAgents.isEmpty {
      plans.append((DewConnect.plan(.init(agents: mcpAgents, parts: [.command, .mcp]), dew: dew, on: machine), false))
    }
    // Check conflicts before writing anything, so a blocked or conflicting agent never leaves partial connections or
    // CLI control enabled if the user clicks Not now.
    var conflictErrors: [String] = []
    var pathNotes: [String] = []
    for entry in plans {
      for step in entry.plan.steps where step.action == .blocked || step.action == .leftAlone {
        let who = step.agents.isEmpty ? "Dew CLI" : step.agents.map(\.displayName).joined(separator: ", ")
        let fallback = step.action == .leftAlone ? "existing config left alone" : "could not update config"
        conflictErrors.append("\(who): \(step.reason ?? fallback)")
      }
      if entry.isShell, !entry.plan.notes.isEmpty {
        pathNotes.append(contentsOf: entry.plan.notes)
      }
    }
    if !conflictErrors.isEmpty {
      pathWarningAcknowledged = false
      agentConnectErrors = conflictErrors + pathNotes
      return false
    }
    // Report shell PATH issues once so the user can fix their profile and retry (reloading PATH above), or click
    // Connect again to connect anyway and finish PATH setup later in Settings without getting trapped in Setup.
    if !pathNotes.isEmpty, !pathWarningAcknowledged {
      pathWarningAcknowledged = true
      agentConnectErrors = pathNotes + ["Click Connect again to continue now, or fix your shell PATH first (you can also finish PATH later in Settings)."]
      return false
    }
    var commandOK = true
    var agentConnected = false
    var failures: [String] = []
    for entry in plans {
      let result = DewConnect.apply(entry.plan, dew: dew, on: machine)
      for step in result.steps {
        switch step.action {
        case .blocked, .failed, .leftAlone:
          if step.kind == .command { commandOK = false }
          let who = step.agents.isEmpty ? "Dew CLI" : step.agents.map(\.displayName).joined(separator: ", ")
          let fallback = step.action == .leftAlone ? "existing config left alone" : (step.action == .blocked ? "could not update config" : "connection failed")
          failures.append("\(who): \(step.reason ?? fallback)")
        case .add, .update, .unchanged:
          if !result.blocked, step.kind == .skill || step.kind == .mcp {
            agentConnected = true
          }
        case .remove:
          break
        }
      }
    }
    if !failures.isEmpty {
      if commandOK && agentConnected {
        failures.append("Some selected agents connected, but CLI control stays off until all errors are resolved or skipped.")
      }
      agentConnectErrors = failures
      return false
    }
    if commandOK && agentConnected {
      env.context.setBoolPreference(.allowCommandLineControl, true)
    }
    agentConnectErrors = []
    pathWarningAcknowledged = false
    return true
  }

  // MARK: Default browser

  private(set) var defaultBrowserName: String?
  private(set) var defaultBrowserURL: URL?
  private(set) var dewIsDefault = false
  /// macOS's prompt is up (the wait after asking).
  private(set) var askingForDefault = false
  /// Asked, and Dew isn't the default: the page says so.
  private(set) var defaultDeclined = false

  // MARK: Welcome

  var keepInDock = true
  /// The "Set Up with Dew" tick: on by default when it shows
  /// (`offersSetup`). Set Up with Dew starts immediately once the card gives way to the browser, and the walkthrough
  /// waits for it.
  var setUpWithDew = true {
    didSet { if oldValue != setUpWithDew { saveProgressIfActive() } }
  }
  /// Pages an import must bring for Set Up with Dew: any. Deliberately no minimum: one of 15 hid it after an 8-page
  /// Arc import.
  static let setupMinimumPages = OnboardingAutoSetup.minimumPages
  /// Persisted import eligibility and spaces flag across a mid-setup relaunch.
  @ObservationIgnored private var keptImportEligible: Bool?
  @ObservationIgnored private var keptImportBroughtSpaces: Bool?

  /// The welcome card offers Set Up with Dew (ticked on by default) and starts it automatically on landing:
  /// an import brought pages or readable bookmarks (including before a mid-setup relaunch) and AI is enabled.
  var offersSetup: Bool {
    OnboardingAutoSetup.shouldStart(
      hasDewAgent: app.map { AppExtras.onboarding?.setUpWithDew($0) != nil } ?? false,
      aiEnabled: app?.backend?.ai.isOn(.chat) == true,
      skippedForReturningAccount: model.skipped,
      importedTabs: importSummary?.tabs,
      importedBookmarks: importSummary?.bookmarks,
      importLanded: importLanded,
      importEligible: keptImportEligible,
      libraryCounts: {
        let counts = setupCounts
        return (counts.pages, counts.bookmarks)
      }
    )
  }

  /// What Set Up with Dew would sort, as the library is now.
  var setupCounts: SetupCounts {
    guard let library = app?.library else { return SetupCounts(pages: 0, bookmarks: 0) }
    return SetupCounts(library: library)
  }
  /// Dew is already in the Dock: the tick is left out (read when the welcome card shows).
  private(set) var isInDock = false
  /// Dew can be kept there: it's in an Applications folder (not run from its disk image or Downloads). Read with
  /// `isInDock`.
  private(set) var canKeepInDock = true
  /// The welcome card offers "Keep Dew in the Dock".
  var offersKeepInDock: Bool { !isInDock && canKeepInDock }

  // MARK: Shell hooks

  /// Setup completed (persisted): the card gives way to the browser.
  @ObservationIgnored var onFinished: () -> Void = {}
  /// Snapshot/test builds: never touch the system default browser.
  @ObservationIgnored var allowsDefaultBrowserChange = true
  /// Tests: stands in for macOS's default-browser prompt (returns once "answered").
  @ObservationIgnored var askForDefault: (() async -> Void)?
  /// macOS's default-browser call while it's out (it returns once its prompt is answered).
  @ObservationIgnored private var macOSCall: Task<Bool, Never>?
  @ObservationIgnored private var defaultAskCancelled = false
  /// Snapshot/test builds: never touch the Dock.
  @ObservationIgnored var allowsDockChange = true
  /// Tests: the Dock as it would be.
  @ObservationIgnored var dock: any SetupDock = SystemDock()
  /// Snapshots: the app taken as the system's default browser (the test Mac's may be Dew itself).
  @ObservationIgnored var defaultBrowserForSnapshots: URL?
  /// Snapshots: the account the welcome card names (none is signed in there), and its user id (its mascot).
  @ObservationIgnored var accountForSnapshots: (name: String, memberSince: Date?, userID: String?)?
  /// Snapshots: the member card held tilted toward this point (−1…1, y down), as if the pointer were there.
  var memberCardTiltForSnapshots: CGPoint?
  /// Snapshots: another name on the member card (a long one, to show two lines).
  var memberNameForSnapshots: String?
  /// Snapshots: the member card doesn't follow the Mac's pointer.
  @ObservationIgnored var memberCardFollowsPointer = true
  /// Completing starts the walkthrough (off for a returning account, and in tests).
  @ObservationIgnored var startsWalkthroughOnCompletion = true

  var env: CommandEnvironment { commands.env }

  @ObservationIgnored private var cachedLaunchState: OnboardingStateStore.State?

  init(commands: CommandSystem, importer: ImportSystem?, userDataDirectory: URL, preloadDefaultBrowser: Bool = true) {
    self.commands = commands
    self.importer = importer
    self.store = OnboardingStateStore(userDataDirectory: userDataDirectory)
    self.cachedLaunchState = LaunchPrefetch.onboardingState(for: userDataDirectory)
    // A new setup shows Browse in peace's ad before the blocker pops it, as the first one did.
    PreviewAdPage.popped = false
    walkthroughMarker = userDataDirectory.appendingPathComponent("walkthrough-after-setup")
    if let importer {
      let flow = ImportFlow(presetTypes: nil)
      flow.inline = true
      importFlow = flow
      importer.inlineFlow = flow
    } else {
      importFlow = nil
    }
    model.canLeave = { [weak self] page in await self?.canLeave(page) ?? true }
    model.onComplete = { [weak self] in self?.finish() }
    // A build without Dew Agent has no AI or Connect agents page.
    model.leftOut = { AppExtras.onboarding == nil ? [.ai, .agents] : [] }
    if preloadDefaultBrowser, needsOnboarding { refreshDefaultBrowser() }
  }

  var needsOnboarding: Bool {
    if let state = cachedLaunchState {
      let args = ProcessInfo.processInfo.arguments
      guard !TestLaunch.has("e2e", in: args), !DevLaunch.skipsOnboarding(args) else { return false }
      return !state.completed
    }
    return store.shouldPresent()
  }

  /// Runs in `app`'s window: its library, and when it's done the card gives way to the browser there.
  func attach(to app: AppState) {
    self.app = app
    importFlow?.isHostShowing = { [weak self, weak app] in
      guard let self, let app else { return false }
      return app.onboarding === self && !app.requiresSignIn
    }
    followSignIn(app)
    resumeWhereItWas()
    onFinished = { [weak app] in
      guard let app else { return }
      app.backend?.account.finishedSetup()
      app.onboarding = nil
      app.refreshDisplayedTabs(immediately: true)
      app.offerSigmaOSDataIfNeeded()
      // The other browser's extensions from folders: their page, once ("Open the page once").
      app.commandSystem?.extensions?.openUnpackedExtensionsPageAfterSetup()
    }
  }

  // MARK: Pages

  private func canLeave(_ page: OnboardingPage) async -> Bool {
    switch page {
    case .apps: applyPickedApps()
    case .browsing: installDewAdBlocker()
    case .defaultBrowser: return await makeDewDefault()
    case .welcome: keepInDockIfAsked()
    default: break
    }
    return true
  }

  /// A relaunch mid-setup (a quit, the import's Quit & Reopen): setup opens at the page it had reached, with what was
  /// decided before it (Start fresh, an import that landed); Back still reaches the browsers.
  private func resumeWhereItWas() {
    let state = cachedLaunchState ?? store.load()
    guard let page = state.resumePage, !model.completed else { return }
    startedFresh = state.startedFresh ?? false
    importLanded = state.importLanded ?? false
    keptShowsApps = state.showsApps
    keptImportEligible = state.importEligibleForDewAgent
    keptImportBroughtSpaces = state.importBroughtSpaces
    updatePath()
    model.go(to: page)
    setUpWithDew = state.setUpWithDew ?? true
  }

  private var currentImportEligibleForDewAgent: Bool? {
    if let summary = importSummary {
      if summary.tabs >= Self.setupMinimumPages { return true }
      return summary.bookmarks > 0 && setupCounts.bookmarks > 0
    }
    return keptImportEligible
  }

  private var currentImportBroughtSpaces: Bool? {
    if let summary = importSummary { return summary.browser.importsSpaces && summary.workspaces > 0 }
    return keptImportBroughtSpaces
  }

  private func saveProgressIfActive() {
    guard !model.completed else { return }
    store.saveProgress(
      page: model.page,
      startedFresh: startedFresh,
      importLanded: importLanded || importSummary != nil,
      showsApps: model.showsApps,
      importEligibleForDewAgent: currentImportEligibleForDewAgent,
      importBroughtSpaces: currentImportBroughtSpaces,
      setUpWithDew: setUpWithDew
    )
  }

  /// The page changed: what it needs.
  func pageDidAppear() {
    cachedLaunchState = nil
    LaunchPrefetch.clearOnboardingState()
    if !model.completed {
      // Where setup is (docs/analytics.md): a page's name, nothing picked on it.
      Analytics.capture(.setupPageShown(model.page.rawValue))
      saveProgressIfActive()
    }
    // Off the import page (Continue, Continue without it, Start fresh): a wait for a System Settings switch stops, so
    // nothing comes in later behind another page.
    if model.page != .importData { stopWaitingForSwitch() }
    // Look opens on its tiles, coming back to it too; the default browser's step on its own column, not What Dew shares.
    if model.page != .look { editingCustomTheme = false }
    if model.page != .defaultBrowser { showingUsageStats = false }
    switch model.page {
    case .importData:
      prepareImportIfNeeded()
    case .apps: adoptAppsAlreadyAdded()
    case .defaultBrowser: refreshDefaultBrowser()
    case .welcome:
      isInDock = dock.contains(Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier)
      canKeepInDock = dock.canAdd(Bundle.main.bundleURL)
    default: break
    }
  }

  var hasPendingWalkthrough: Bool { FileManager.default.fileExists(atPath: walkthroughMarker.path) }

  /// Consumes a pending walkthrough marker (if any) when the user starts the walkthrough manually while Set Up with
  /// Dew Agent is still running, returning its saved cohort.
  func consumePendingWalkthroughCohort() -> TourCohort? {
    guard FileManager.default.fileExists(atPath: walkthroughMarker.path) else { return nil }
    let cohort = (try? String(contentsOf: walkthroughMarker, encoding: .utf8))
      .flatMap { TourCohort(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? .fresh
    try? FileManager.default.removeItem(at: walkthroughMarker)
    return cohort
  }

  private func finish() {
    cachedLaunchState = nil
    LaunchPrefetch.clearOnboardingState()
    store.markCompleted()
    // The short setup has no Browse in peace: the pick (on by default) installs now.
    installDewAdBlocker()
    let setsUp = offersSetup && setUpWithDew
    let broughtSpaces = currentImportBroughtSpaces ?? false
    onFinished()
    let cohort: TourCohort = broughtSpaces ? .imported : .fresh
    guard setsUp, let app, let setUpWithDew = AppExtras.onboarding?.setUpWithDew(app) else {
      app?.hints?.setupFinished(cohort: cohort, tour: startsWalkthroughOnCompletion, dewAgentSetup: false)
      return
    }
    // Set Up with Dew starts immediately when they land in the browser, and the walkthrough with it.
    setUpWithDew(app, false)
    app.hints?.setupFinished(cohort: cohort, tour: startsWalkthroughOnCompletion, dewAgentSetup: false)
  }

  /// Launched with the walkthrough still waiting for a setup from the last run (it quit first): the walkthrough now.
  func resumeWalkthroughIfWaiting() {
    guard !needsOnboarding, hasPendingWalkthrough else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      guard let self, let cohort = self.consumePendingWalkthroughCohort() else { return }
      guard self.app?.hints?.ledger.setupFinished != true else { return }
      self.app?.hints?.setupFinished(cohort: cohort, tour: true)
    }
  }

  /// The route was taken (`follow(_:)`): a later check-in doesn't change it under the user.
  @ObservationIgnored private var routeTaken = false

  /// The signed-in account's route (`DewAccount.SetupRoute`), taken once, before setup has moved on: the whole setup, or
  /// the short one (its library comes by sync, which the account's routing turns on: `AppState.syncLibraryOnNewMac`).
  func follow(_ route: DewAccount.SetupRoute) {
    guard !routeTaken, !model.completed else { return }
    let untouched = model.page == .importData && model.importStage == .pick
    switch route {
    case .full:
      routeTaken = true
    case .short:
      // A setup already under way (resumed past the browsers) keeps its path unless it's on the short one's pages.
      guard untouched || [.defaultBrowser, .welcome].contains(model.page) else { routeTaken = true; return }
      routeTaken = true
      model.takeShortPath()
    case .serverWithoutFlag:
      break
    }
  }

  /// A returning account already completed setup on another profile/device.
  func completeForReturningAccount() {
    guard !model.completed else { return }
    startsWalkthroughOnCompletion = false
    model.complete(skipped: true)
  }

  /// Pick your apps comes when the import brings no applets: the browser picked doesn't (anything but Arc or Zen), the
  /// import didn't, or there's no import.
  private func updatePath() {
    if startedFresh { model.showsApps = true; return }
    if let summary = importSummary { model.showsApps = summary.applets == 0 && libraryAppletCount == 0; return }
    // Before a relaunch: what it brought is in the library now.
    // Before a relaunch: the path as it was (the library now holds the apps setup added, which mustn't take Pick your
    // apps away), else what it brought.
    if importLanded { model.showsApps = keptShowsApps ?? (libraryAppletCount == 0); return }
    model.showsApps = !(importFlow?.browser?.importsSidebar ?? false)
  }

  private var libraryAppletCount: Int { app.map { $0.library.applets(for: $0.library.currentWorkspace).count } ?? 0 }

  // MARK: Import

  /// Readies the import page once: the browsers on this Mac, and the one a "Quit & Reopen" left waiting (it goes on), else
  /// the system default, else the first with something to bring. Reads nothing macOS protects: this pick is Dew's, not
  /// the person's, so a protected browser's folder isn't even listed (a turned-down listing may bring macOS's notice or
  /// a Files & Folders switch) until they pick it or go on.
  func prepareImportIfNeeded() {
    guard !importPrepared, let importer, let flow = importFlow else { return }
    importPrepared = true
    importer.loadAppIcons()
    importer.refreshBrowsers(flow)
    let pending = importer.takePendingImport().flatMap { $0.inline ? $0 : nil }
    let sources = SetupImport.sources(flow)
    if let browser = pending?.browser ?? sources.first(where: \.hasData)?.browser {
      select(browser, types: pending?.types, checksAccess: false)
    }
    if pending != nil {
      model.importStage = .what
      bringItOver()
    }
  }

  /// The browsers offered (`SetupImport.sources`).
  var sources: [ImportBrowserOption] { importFlow.map(SetupImport.sources) ?? [] }
  var selectedBrowser: ImportBrowser? { importFlow?.browser }
  var selectedSourceName: String { importFlow?.browser?.displayName ?? "your browser" }

  func chooseSource(_ browser: ImportBrowser) {
    guard let flow = importFlow, flow.stage != .importing, flow.browser != browser else { return }
    select(browser)
  }

  private func select(_ browser: ImportBrowser, types: [ImportDataType]? = nil, checksAccess: Bool = true) {
    guard let importer, let flow = importFlow else { return }
    flow.initialTypes = types ?? SetupImport.initialTypes(browser)
    importer.select(browser, in: flow, checksAccess: checksAccess)
    updatePath()
  }

  /// Continue on the browsers: pick profiles when the browser has two or more, else straight to what comes over.
  func showWhatComesOver() async {
    guard let flow = importFlow, let browser = flow.browser else { startFresh(); return }
    if let check = flow.accessCheck {
      await check.value
      guard flow.accessCheck == check else { return }
    }
    // The profiles' count decides the next stage: a click before it lands waits for it.
    if flow.scanning, let count = flow.scanTask {
      await count.value
      // Another pick since the click started a new count: that click is void.
      guard flow.scanTask == count else { return }
    }
    guard model.page == .importData, model.importStage == .pick, flow.browser == browser else { return }
    model.importStage = importProfiles.isEmpty ? .what : .profiles
  }

  /// Continue on Pick your profiles: move onto what comes over, or Start fresh when every profile is unticked.
  func continueFromProfiles() {
    guard let flow = importFlow, flow.browser != nil, !flow.includedProfiles.isEmpty else {
      startFresh()
      return
    }
    model.importStage = .what
  }

  /// The rows of what comes over (`SetupImport.rows`).
  var importRows: [SetupImportRow] { importFlow.map(SetupImport.rows) ?? [] }

  /// The row is ticked: all its kinds are.
  func isOn(_ row: SetupImportRow) -> Bool {
    guard let flow = importFlow else { return false }
    return row.types.isSubset(of: flow.selectedTypes)
  }

  func toggle(_ row: SetupImportRow) {
    guard let flow = importFlow, flow.stage != .importing else { return }
    if isOn(row) { flow.selectedTypes.subtract(row.types) } else { flow.selectedTypes.formUnion(row.types) }
  }

  /// The browser's profiles when it has several (each ticked unless left out), else none.
  var importProfiles: [ImportProfile] { importFlow.map { $0.showsProfiles ? $0.profiles : [] } ?? [] }
  func isProfileOn(_ profile: ImportProfile) -> Bool { importFlow?.isIncluded(profile) ?? false }

  func toggleProfile(_ profile: ImportProfile) {
    guard let importer, let flow = importFlow, flow.stage != .importing else { return }
    importer.toggleProfile(profile, in: flow)
  }

  /// Something came over (the result, and the user's library in the preview from then on).
  var importSummary: BrowserImportSummary? {
    guard let summary = importFlow?.summary, !summary.succeeded.isEmpty else { return nil }
    return summary
  }

  /// "Bring it over": the one call that gets what macOS needs first and imports with progress. The page then follows
  /// the flow: bringing it over, waiting for a switch in System Settings, a problem with what to do, or what landed.
  func bringItOver() {
    guard let importer, let flow = importFlow, flow.browser != nil, flow.stage != .importing else { return }
    // Back from Start fresh to an import: what it brings decides Pick your apps.
    startedFresh = false
    model.importStage = .importing
    importer.startImport(flow)
    followImport()
  }

  /// Mirrors the flow on the page until the import is over (or the page is left).
  private func followImport() {
    importFollower?.cancel()
    importFollower = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self, let flow = self.importFlow, self.model.page == .importData else { return }
        let stage = Self.stage(of: flow)
        if self.model.importStage != stage { self.model.importStage = stage }
        if stage == .done { self.updatePath() }
        if flow.stage == .finished, flow.progress == nil { return }
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
  }

  /// The page's stage for the flow's state: bringing it over (or checking with macOS), what landed, else what comes over
  /// (with its heads-up, the wait for a switch, or a problem).
  static func stage(of flow: ImportFlow) -> OnboardingImportStage {
    if flow.stage == .importing || flow.access == .checking { return .importing }
    if let summary = flow.summary, !summary.succeeded.isEmpty { return .done }
    return .what
  }

  /// Asks again for what was declined, or tries the wait's switch again.
  func retryImport() {
    guard let importer, let flow = importFlow else { return }
    if flow.problem != nil {
      importer.retryDeclined(flow)
    } else {
      importer.startImport(flow)
    }
    followImport()
  }

  /// Goes on without what's left: what came over stays (and the page shows it), or, with nothing, Start fresh.
  func continueWithoutRest() {
    guard let importer, let flow = importFlow else { return }
    if flow.stage == .importing { importer.cancelImport(flow); return }
    if importSummary != nil {
      importer.finishWithoutDeclined(flow)
      model.importStage = .done
      updatePath()
    } else if flow.problem?.canContinueWithout == true {
      // Nothing came over yet, but some of it can (Safari's second folder left private).
      importer.finishWithoutDeclined(flow)
      followImport()
    } else {
      importer.cancelImport(flow)
      flow.problem = nil
      startFresh()
    }
  }

  /// Continue on what landed: what's left out stays out.
  func leaveImport() {
    if let importer, let flow = importFlow {
      if flow.problem != nil { importer.finishWithoutDeclined(flow) }
    }
    importFollower?.cancel()
    updatePath()
    model.advance()
  }

  /// The chevron. From what comes over back to the browsers, the page stops following the import, and a wait for a System
  /// Settings switch stops (it doesn't go on behind the browsers once the switch is on).
  func goBack() {
    if model.page == .look, editingCustomTheme { closeCustomTheme(); return }
    if model.page == .defaultBrowser, showingUsageStats { closeUsageStats(); return }
    if model.page == .importData, model.importStage == .what {
      importFollower?.cancel()
      if stopWaitingForSwitch() { importFlow?.problem = nil }
    }
    model.back(importHasProfiles: !importProfiles.isEmpty)
  }

  /// Signing out (setup gives way to the sign-in card): a wait for a System Settings switch stops, so it can't go on by
  /// itself after signing back in; the page then says it was cancelled, with Try again.
  private func followSignIn(_ app: AppState) {
    withObservationTracking {
      _ = app.requiresSignIn
    } onChange: { [weak self, weak app] in
      Task { @MainActor [weak self, weak app] in
        guard let self, let app else { return }
        if app.requiresSignIn { self.stopWaitingForSwitch() }
        self.followSignIn(app)
      }
    }
  }

  /// Stops a wait for a System Settings switch (Files & Folders, Full Disk Access) or for Safari's folder panel (it
  /// closes); true if one was waiting.
  @discardableResult private func stopWaitingForSwitch() -> Bool {
    guard let importer, let flow = importFlow,
          [.waitingForBrowserData, .waitingForFullDiskAccess, .authorizingFolder].contains(flow.access) else { return false }
    importer.cancelImport(flow)
    return true
  }

  /// Safari's data stays private (its folder wasn't authorized): Full Disk Access instead, and the import goes on once
  /// it's on. Otherwise just the pane.
  func openSettings(for permission: ImportPermission) {
    // A wait already has its pane open: just the pane again.
    guard permission != .keychain, let importer, let flow = importFlow, [.needsFullDiskAccess, .denied].contains(flow.access) else {
      importer?.openSettings(for: permission)
      return
    }
    importer.allowInSettings(flow)
    followImport()
  }

  func relaunchToContinue() {
    guard let importer, let flow = importFlow else { return }
    importer.relaunchToContinue(flow)
  }

  /// "Start fresh": no import; the user's own (empty) library from now on, and Pick your apps next.
  func startFresh() {
    startedFresh = true
    model.showsApps = true
    model.go(to: .apps)
  }

  // MARK: Apps

  /// Places left for picks: six less the applets already there (not counting setup's own picks).
  var appletPlaces: Int {
    let setupAdded = Set(addedApplets.values)
    let existing = app.map { $0.library.applets(for: $0.library.currentWorkspace).filter { !setupAdded.contains($0.id) }.count } ?? 0
    return max(0, BrowserLibrary.maxApplets - existing)
  }

  func togglePick(_ id: String) {
    if let index = pickedApps.firstIndex(of: id) {
      pickedApps.remove(at: index)
    } else if pickedApps.count < appletPlaces {
      pickedApps.append(id)
    }
  }

  /// Continue on Pick your apps: the picks become applets (not opened), and the ones unpicked since go.
  private func applyPickedApps() {
    guard let app else { return }
    for (id, tabID) in addedApplets where !pickedApps.contains(id) {
      if let tab = app.library.allApplets.first(where: { $0.id == tabID }) { app.library.removeApplet(tab) }
      addedApplets[id] = nil
    }
    for id in pickedApps where addedApplets[id] == nil {
      guard let catalog = AppletCatalog.all.first(where: { $0.id == id }) else { continue }
      if let tab = app.actions.addApplet(url: catalog.url, title: catalog.name, open: false) { addedApplets[id] = tab.id }
    }
  }

  /// The tiles' apps already among the applets that setup isn't keeping track of: added before a relaunch (setup starts
  /// over, its picks stay in the sidebar). They show picked and count as setup's, so picking one again doesn't add it a
  /// second time, and unpicking it takes it off as it would have before the relaunch.
  private func adoptAppsAlreadyAdded() {
    guard let app else { return }
    let tracked = Set(addedApplets.values)
    for applet in app.library.applets(for: app.library.currentWorkspace) where !tracked.contains(applet.id) {
      guard let host = AppletCatalog.normalizedHost(applet.url?.host()),
            let choice = Self.appChoices.first(where: { choice in
              addedApplets[choice.id] == nil && AppletCatalog.all.first { $0.id == choice.id }?.hosts.contains(host) == true
            }) else { continue }
      addedApplets[choice.id] = applet.id
      if !pickedApps.contains(choice.id) { pickedApps.append(choice.id) }
    }
  }

  /// Picks Continue will add (not already applets): what its "Add N apps" counts.
  var newPickCount: Int { pickedApps.filter { addedApplets[$0] == nil }.count }

  /// "Skip for now".
  func skipApps() {
    pickedApps = Array(addedApplets.keys)
    model.advance()
  }

  // MARK: Look

  var colorScheme: ColorSchemeSetting {
    get { env.context.colorScheme }
    set { env.context.colorScheme = newValue }
  }

  /// The Custom theme's colours (the theme picker's; Settings' Edit theme changes the same).
  var customTheme: CustomTheme {
    get { env.context.customTheme }
    set { env.context.customTheme = newValue }
  }

  /// Look shows the theme picker in place of the tiles (Personal picked), the app on the right following it.
  var editingCustomTheme = false

  /// Personal's tile: picks the Custom theme and opens the picker.
  func editCustomTheme() {
    colorScheme = .custom
    model.moveWithinPage(back: false)
    editingCustomTheme = true
  }

  /// Back from the picker to the tiles (Personal stays picked).
  func closeCustomTheme() {
    model.moveWithinPage(back: true)
    editingCustomTheme = false
  }

  /// The passwords the import brought ("214" from "Arc"), for The basics.
  var importedPasswords: (count: String, source: String)? {
    guard let summary = importSummary, summary.passwords > 0 else { return nil }
    return (SetupImport.format(summary.passwords), summary.browser.displayName)
  }

  // MARK: App icon

  /// Dew's icon in the Dock (Settings › General › Look's App icon): picked here, it's on the Dock at once.
  var appIcon: AppIconController.Choice {
    get { AppIconController.shared.choice }
    set { AppIconController.shared.select(newValue) }
  }

  // MARK: Basics

  var settings: CommandSettings { env.settings.settings }

  var extensionDefaults: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  /// Settings › General's "Share usage stats" (docs/analytics.md), on the default browser's step as a tick
  /// off, nothing at all is sent, as from Settings.
  var shareUsageStats: Bool {
    get { env.context.boolPreference(.shareUsageStats) }
    set { env.context.setBoolPreference(.shareUsageStats, newValue) }
  }

  /// The default browser's step shows What Dew shares (`AnalyticsDisclosure`) in its column, the switch on top: a move
  /// inside the step, as Look's Personal picker. Done, or the chevron, goes back.
  var showingUsageStats = false

  /// "See what’s shared".
  func showUsageStats() {
    model.moveWithinPage(back: false)
    showingUsageStats = true
  }

  /// Back to the default browser's own column.
  func closeUsageStats() {
    model.moveWithinPage(back: true)
    showingUsageStats = false
  }

  /// Settings › AI's "AI" switch: every Dew AI feature.
  var aiOn: Bool { AppExtras.isPresent && (env.backend?.ai.enabled ?? true) }

  func setAI(_ on: Bool) { env.backend?.ai.enabled = on }

  /// The ad blocker isn't off (Dew's own, or an extension).
  var adBlockerOn: Bool { (extensionDefaults?.currentAdBlocker ?? ExtensionDefaults.builtIn) != ExtensionDefaults.off }

  /// The extension blocking ads, when it's another than Dew's own (uBlock Origin Lite).
  var adBlockerExtensionName: String? {
    guard let provider = extensionDefaults, adBlockerOn,
          provider.currentAdBlocker != ExtensionDefaults.builtIn, provider.currentAdBlocker != UBlockOriginLite.id else { return nil }
    return provider.adBlockerChoices.first { $0.id == provider.currentAdBlocker }?.title
  }

  /// The blocker that was on when the switch turned it off: on again, the same one comes back (an extension stays the
  /// extension), not Dew's own in its place.
  @ObservationIgnored private var adBlockerBeforeOff: String?

  /// Browse in peace starts with the ad blocker off, once a setup, so the person has time to turn it on and see the ad
  /// go away: the ad stays on the page until they turn the
  /// blocker on and it pops. Left off, it stays off: that's their choice on the page. Not again once the ad has popped.
  @ObservationIgnored private var adBlockerStartedOff = false

  func adBlockerStartsOff() {
    guard !adBlockerStartedOff, !PreviewAdPage.popped else { return }
    adBlockerStartedOff = true
    if adBlockerOn { setAdBlocker(on: false) }
  }

  /// Browse in peace's switch: off, or back to what blocked ads before (Dew's own the first time). Dew's own installs
  /// once the person leaves the page with it on (`installDewAdBlocker`), not while they're deciding.
  func setAdBlocker(on: Bool) {
    guard let provider = extensionDefaults else { return }
    let (set, keep) = ExtensionDefaults.adBlocker(on: on, current: provider.currentAdBlocker, before: adBlockerBeforeOff)
    adBlockerBeforeOff = keep
    provider.setDefaultInSetup(set, kind: .adBlocker)
  }

  /// Dew's ad blocker (uBlock Origin Lite) installs behind the next pages, quietly, when it's the pick.
  private func installDewAdBlocker() {
    commands.extensions?.installDewAdBlocker(announce: false)
  }

  func setSearchEngine(_ engine: SearchEngine) { env.settings.settings.preferredSearchEngine = engine }
  func setShortcutMode(_ mode: ShortcutMappingMode) { env.setMappingMode(mode) }

  // MARK: Default browser

  func refreshDefaultBrowser() {
    // The launch's first look was taken on another thread while the engine started (`LaunchPrefetch`); later ones here.
    let early = LaunchPrefetch.takeDefaultBrowser()
    let browser = defaultBrowserForSnapshots.map(DefaultBrowserApp.init(url:)) ?? early ?? DefaultBrowserApp.current()
    dewIsDefault = browser.bundleIdentifier == Bundle.main.bundleIdentifier
    defaultBrowserURL = browser.url
    defaultBrowserName = browser.name
  }

  /// "Make Dew my default": asks macOS (the system shows its prompt) and waits for the answer: macOS's no, or a yes
  /// read back, or its prompt gone (`DefaultBrowserWait`), whichever comes first. Stays on the page when declined, and
  /// says so. While the prompt is up the page waits (`askingForDefault`): the preview and Back follow it; Not now goes on.
  private func makeDewDefault() async -> Bool {
    refreshDefaultBrowser()
    if dewIsDefault { return true }
    let ask: (() async -> Void)? = askForDefault ?? (allowsDefaultBrowserChange ? { [weak self] in
      guard let self else { return }
      // A call still out (Not now left its prompt up, then Back and ask again): wait on it rather than ask twice.
      let call = macOSCall ?? Task { await DefaultBrowser.askMacOS() }
      macOSCall = call
      _ = await DefaultBrowserWait(ask: { await call.value }, isDefault: { DefaultBrowser.isDew },
                                   promptShowing: { IntroStage.promptShowing }, changing: { DefaultBrowser.handlesHTTP },
                                   stopped: { [weak self] in self?.defaultAskCancelled ?? true },
                                   onAnswer: { [weak self] in
                                     self?.macOSCall = nil
                                     self?.defaultAnswerArrived()
                                   }).run()
    } : nil)
    guard let ask else { return true }
    // One ask at a time (Return fires the button too): two would mean two of macOS's prompts.
    guard !askingForDefault else { return false }
    askingForDefault = true
    defaultAskCancelled = false
    // Asking again after a decline: the page says macOS is about to ask, not that it was declined.
    defaultDeclined = false
    defer { askingForDefault = false }
    await ask()
    refreshDefaultBrowser()
    defaultDeclined = !dewIsDefault && !defaultAskCancelled
    if dewIsDefault { Analytics.capture(.defaultBrowserSet(from: "setup")) }
    return dewIsDefault
  }

  /// Not now while macOS asks (someone who never answers would wait for ever): setup goes on. Dew
  /// can't take macOS's prompt away, so it stays until it's answered, and the answer still counts (`defaultAnswerArrived`).
  func notNowWhileAsking() {
    guard askingForDefault else { return }
    defaultAskCancelled = true
    model.advance()
  }

  /// macOS's call came back after the page stopped waiting (its prompt had gone, or Not now): the page reads the
  /// default browser again, so a yes that was slow to show, or came after Not now, still counts.
  private func defaultAnswerArrived() {
    guard !askingForDefault else { return }
    refreshDefaultBrowser()
    if dewIsDefault { defaultDeclined = false }
  }

  // MARK: Welcome

  /// The account's name for the card ("you're in, Ada"): the first name.
  var memberName: String {
    if let name = memberNameForSnapshots { return name }
    if let account = accountForSnapshots { return account.name }
    return MemberCard.name(for: env.backend?.account.profile)
  }

  var firstName: String { memberName.split(separator: " ").first.map(String.init) ?? memberName }

  /// When the account started (its first sign-in), if the backend says.
  var memberSince: Date? { accountForSnapshots.map(\.memberSince) ?? env.backend?.account.profile?.createdAt }

  /// The card's look (`MemberMascot.look(for:)`): the account's own mascot, landscape and window, from its user id;
  /// Nibbles on a starry night in the arch without one.
  var memberLook: MemberLook {
    MemberMascot.look(for: accountForSnapshots.map(\.userID) ?? env.backend?.account.profile?.userID)
  }

  private func keepInDockIfAsked() {
    guard keepInDock, offersKeepInDock, allowsDockChange else { return }
    if dock.add(Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier) { isInDock = true }
  }

}

// MARK: The Dock

/// The Dock's kept apps (`com.apple.dock` `persistent-apps`).
@MainActor
protocol SetupDock {
  func contains(_ appURL: URL, bundleID: String?) -> Bool
  /// Adds the app at the end of the kept apps; false when it couldn't.
  func add(_ appURL: URL, bundleID: String?) -> Bool
  /// The app at `appURL` can be kept there (`add` would take it).
  func canAdd(_ appURL: URL) -> Bool
}

extension SetupDock {
  func canAdd(_ appURL: URL) -> Bool { true }
}

/// The real Dock: its preferences, then a restart of the Dock so it shows (as the Dock's own "Keep in Dock" would).
/// Only for an app in an Applications folder: a development build elsewhere is left out.
struct SystemDock: SetupDock {
  private static var domain: CFString { "com.apple.dock" as CFString }
  private static var key: CFString { "persistent-apps" as CFString }

  func contains(_ appURL: URL, bundleID: String?) -> Bool {
    let tiles = CFPreferencesCopyAppValue(Self.key, Self.domain) as? [[String: Any]] ?? []
    return tiles.contains { tile in
      guard let data = tile["tile-data"] as? [String: Any] else { return false }
      if let bundleID, (data["bundle-identifier"] as? String)?.caseInsensitiveCompare(bundleID) == .orderedSame { return true }
      let file = (data["file-data"] as? [String: Any])?["_CFURLString"] as? String
      return file.flatMap(URL.init(string:))?.standardizedFileURL.path == appURL.standardizedFileURL.path
    }
  }

  /// Only an app in an Applications folder: one run from its disk image (gone once it's ejected) or Downloads isn't kept.
  func canAdd(_ appURL: URL) -> Bool {
    let path = appURL.standardizedFileURL.path
    return ["/Applications/", NSHomeDirectory() + "/Applications/"].contains { path.hasPrefix($0) }
  }

  func add(_ appURL: URL, bundleID: String?) -> Bool {
    let path = appURL.standardizedFileURL.path
    guard canAdd(appURL), !contains(appURL, bundleID: bundleID) else { return false }
    var tiles = CFPreferencesCopyAppValue(Self.key, Self.domain) as? [[String: Any]] ?? []
    var data: [String: Any] = [
      "file-data": ["_CFURLString": appURL.absoluteString, "_CFURLStringType": 15],
      "file-label": FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""),
      "file-type": 41,
    ]
    if let bundleID { data["bundle-identifier"] = bundleID }
    tiles.append(["tile-data": data, "tile-type": "file-tile"])
    CFPreferencesSetAppValue(Self.key, tiles as CFArray, Self.domain)
    guard CFPreferencesAppSynchronize(Self.domain) else { return false }
    // The Dock reads its kept apps when it starts.
    let restart = Process()
    restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
    restart.arguments = ["Dock"]
    try? restart.run()
    return true
  }
}
