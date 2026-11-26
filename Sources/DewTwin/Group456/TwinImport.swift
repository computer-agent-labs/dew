import AppKit
import DewCore
import QuartzCore

// The import sheet (Import/Views/SyncBrowserViews.swift, in AppKit and Core Animation; main's redesign a50b60fbc..73902434a):
// the setup's single column on the setup's glass, its step header, title, browser rows, profile picker, the kinds in their
// well, callouts and "All moved in", built from the setup's own pieces (TwinSetupPieces.swift).

// MARK: - The sheet

/// `.syncBrowserView` (SyncBrowserViews.swift's `SyncBrowserModalView`): the import flow (`TwinMigrateBrowserView`) 28 pt
/// in at the sides, 20 from the top and 18 from the bottom, on the panel's glass from macOS 26 (r18, its rim 1 pt in) with
/// the setup's neutral frost over it unless `-setupGlass tinted` (the theme's background before), the panel's 1 pt
/// primary 5 % outline and its resting shadow. 432 pt wide (`ModalLayout`), 568 pt high on every step (main d9b2829ed:
/// the sheet never grows or shrinks; tall lists scroll inside), less in a short window, where it stops 24 pt above the
/// window's bottom (at least 240). Closing it tells the importer (`importViewDidClose`).
@MainActor
final class TwinSyncBrowserModalView: NSView {
  /// The 18 pt of the app's other sheets (Settings, the dialogs).
  static let cornerRadius: CGFloat = 18
  /// One height for every step (today's `preferredHeight`; the stand-in `SyncBrowserModalView` the tests read).
  static let preferredHeight = SyncBrowserModalView.preferredHeight
  /// In a short window the card stops this far above the window's bottom.
  static let bottomClearance = SyncBrowserModalView.bottomClearance

  private let app: AppState
  let importer: ImportSystem
  let flow: ImportFlow
  private var glass: TwinPanelGlass?
  private var frost: TwinSetupNeutralFrost?
  private let solid = TwinSetupLayers.quiet(TwinStillLayer())
  private let outline = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let content: TwinMigrateBrowserView
  private var closed = false
  /// The height today's modal layer offers the sheet (the window under its top), set by the modal layer before it asks
  /// for `fittingSize`; nil: the full height.
  var offeredHeight: CGFloat?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    content = TwinMigrateBrowserView(app: app, importer: importer, flow: flow)
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    // `panelOverlay`'s resting shadow: grey 3 % (r3, 1 pt down).
    layer?.shadowColor = NSColor(white: 0.1, alpha: 1).cgColor
    layer?.shadowOpacity = 0.03
    layer?.shadowRadius = 3
    layer?.shadowOffset = TwinShadow.offset(down: 1, for: layer)
    if LiquidGlass.isAvailable {
      let glass = TwinPanelGlass(app: app)
      glass.cornerRadius = Self.cornerRadius
      glass.rimInset = 1
      addSubview(glass)
      self.glass = glass
      if SetupGlassLook.neutral {
        let frost = TwinSetupNeutralFrost()
        frost.cornerRadius = Self.cornerRadius
        addSubview(frost)
        self.frost = frost
      }
    } else {
      solid.cornerRadius = Self.cornerRadius
      solid.cornerCurve = .continuous
      layer?.addSublayer(solid)
    }
    addSubview(content)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    setAccessibilityIdentifier("import.modal")
    E2EViewFramesTwin.tag(self, "import.sheet")
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `.onDisappear`.
  override func removeFromSuperview() {
    if !closed {
      closed = true
      content.dismantle()
      paletteObservation?.cancel()
      importer.importViewDidClose(flow)
    }
    super.removeFromSuperview()
  }

  /// `height: min(preferredHeight, max(240, window − top − 24))` (CommandModalLayer's, main d9b2829ed).
  private var sheetHeight: CGFloat {
    guard let offeredHeight else { return Self.preferredHeight }
    return min(Self.preferredHeight, max(240, offeredHeight - Self.bottomClearance))
  }

  override var fittingSize: NSSize {
    NSSize(width: ModalLayout.dimensions(for: .syncBrowserView(importTypes: nil)).width ?? 432, height: sheetHeight)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let panel = bounds
    glass?.frame = panel
    frost?.frame = panel
    solid.frame = panel
    solid.backgroundColor = colors.background.cgColor(in: appearance)
    // `.smoothCornerRadius(18, insetBy: 1)` with the outline `RoundedRectangle(18).inset(by: 0.5).stroke(primary 5 %)`.
    outline.frame = bounds
    outline.path = TwinShapes.continuous(panel.insetBy(dx: 0.5, dy: 0.5), radius: Self.cornerRadius - 0.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    layer?.shadowPath = TwinShapes.continuous(panel, radius: Self.cornerRadius)
    content.frame = CGRect(x: 28, y: 20, width: max(0, panel.width - 56), height: max(0, panel.height - 38))
  }
}

// MARK: - The flow

/// The import flow (SyncBrowserViews.swift's `MigrateBrowserView`): Pick browser → Pick your profiles (two or more) →
/// What comes over → All moved in. The step header (`import.back`, `import.steps`; no way back while it works) with the
/// browser's pill on the right from step 2; the step's title (the brand font 32) 14 pt under it; the step's body 14 pt under that,
/// taking what's left; the actions 14 pt above the bottom (the main one, then the quiet one 4 pt under it). A new step
/// slides its body in 10 pt from the side it comes from as the old one fades (ease in-out 0.22 s, which every change made
/// with the step's change takes).
@MainActor
final class TwinMigrateBrowserView: NSView, TwinSetupKeyboardScope {
  private let app: AppState
  let importer: ImportSystem
  let flow: ImportFlow
  private var header: TwinSetupStepHeader!
  private var pill: TwinImportBrowserPill?
  private let titleView = TwinSetupTitle(title: "", subtitle: "")
  private var body: TwinImportStageView?
  private var bodyKey: String?
  private var probe: TwinSetupDecor?
  private let primary: TwinSetupPrimaryButton
  private var secondary: TwinSetupSecondaryButton?
  private var secondarySpec: SecondarySpec?
  private var observation: TwinObservation?
  /// `@State showsAllBrowsers`, `isBack`, `continueToken`.
  private var showsAllBrowsers = false
  private var isBack = false
  private var continueToken: UUID?
  /// Today's sheet is SwiftUI Buttons: with keyboard navigation on, Tab moves through Back, the step's rows in their order,
  /// then the main action and the quiet one, and stays in the sheet while none of them can be pressed ("Stopping…").
  private lazy var keyboard = TwinSetupKeyboardLoop(self, holdsTab: true) { [weak self] in
    guard let self else { return [] }
    return [self.header, self.body, self.primary, self.secondary]
  }

  private struct SecondarySpec: Equatable {
    var title: String
    var disabled: Bool
  }

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    primary = TwinSetupPrimaryButton(title: "Continue", id: "import.primary") {}
    super.init(frame: .zero)
    wantsLayer = true
    header = TwinSetupStepHeader(step: 1, count: 3, idPrefix: "import") { [weak self] in
      guard let self else { return }
      self.isBack = true
      self.importer.goBack(self.flow)
    }
    addSubview(header)
    addSubview(titleView)
    addSubview(primary)
    E2EViewFramesTwin.tag(titleView, "import.title")
    refresh(motion: nil)
    observation = TwinObservation(read: { [weak self] in _ = self?.state() }, changed: { [weak self] in self?.refresh(motion: $0) })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { keyboard.start() } else { keyboard.stop() }
  }

  func dismantle() {
    observation?.cancel()
    keyboard.stop()
  }

  // MARK: What it shows

  private var busy: Bool { flow.stage == .importing || flow.access == .checking || flow.access == .authorizingFolder }

  private var stepCount: Int { flow.showsProfiles ? 4 : 3 }

  private var stepNumber: Int {
    switch flow.stage {
    case .chooseBrowser: return 1
    case .profiles: return 2
    case .confirm, .importing: return flow.showsProfiles ? 3 : 2
    case .finished: return stepCount
    }
  }

  private var showsBack: Bool {
    switch flow.stage {
    case .chooseBrowser, .importing, .finished: return false
    case .profiles, .confirm: return true
    }
  }

  private var stageTitle: String {
    switch flow.stage {
    case .chooseBrowser:
      if let single = flow.presetTypes?.first, flow.presetTypes?.count == 1 { return "Import \(single.title.lowercased())" }
      return "Bring it all over"
    case .profiles: return "Pick your profiles"
    case .confirm, .importing:
      if flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess { return "Allow access" }
      return "What comes over"
    case .finished: return "All moved in"
    }
  }

  private var stageKey: String {
    switch flow.stage {
    case .chooseBrowser: return "pick"
    case .profiles: return "profiles"
    case .confirm, .importing: return "what"
    case .finished: return "done"
    }
  }

  /// Everything the sheet shows, read inside the observation.
  private struct State: Equatable {
    var key: String
    var step: Int
    var count: Int
    var canGoBack: Bool
    var showsBack: Bool
    var title: String
    var pill: TwinImportBrowserPill.State?
    var body: TwinImportBody
    var primary: PrimarySpec
    var secondary: SecondarySpec?
  }

  private struct PrimarySpec: Equatable {
    var title: String
    var progress: Double?
    var disabled: Bool
    var start: Bool
  }

  private func state() -> State {
    State(key: stageKey, step: stepNumber, count: stepCount, canGoBack: !busy, showsBack: showsBack, title: stageTitle,
          pill: pillState(), body: bodyState(), primary: primarySpec(), secondary: secondarySpecNow())
  }

  /// "Chrome · 2 of 3 profiles" on steps 2–4 (no preview pane in the sheet).
  private func pillState() -> TwinImportBrowserPill.State? {
    guard flow.stage != .chooseBrowser, let browser = flow.browser else { return nil }
    var note: String?
    if flow.stage != .profiles, flow.showsProfiles {
      let included = flow.includedProfiles.count
      let total = flow.profiles.count
      note = included == total ? "\(total) profiles" : "\(included) of \(total) profiles"
    }
    let image = importer.iconImage(for: browser)
    return .init(browser: browser, note: note, icon: image.map { ObjectIdentifier($0) }, image: image)
  }

  private var orderedSources: [ImportBrowserOption] { SetupImport.sources(flow) }
  private var showsSigmaOS: Bool { importer.isLegacySigmaOSAvailable && flow.presetTypes == nil }

  private func bodyState() -> TwinImportBody {
    switch flow.stage {
    case .chooseBrowser:
      let sources = orderedSources.map { option -> TwinImportBody.Source in
        let image = importer.iconImage(for: option.browser)
        return .init(browser: option.browser, title: option.browser.displayName, detail: SetupImport.detail(option), hasData: option.hasData,
                     icon: image.map { ObjectIdentifier($0) }, image: image)
      }
      let sigmaImage = showsSigmaOS ? importer.legacySigmaOSIconImage() : nil
      return .chooser(.init(sources: sources, sigmaOS: showsSigmaOS, sigmaIcon: sigmaImage.map { ObjectIdentifier($0) }, sigmaImage: sigmaImage,
                            showsAll: showsAllBrowsers, picked: flow.browser))
    case .profiles:
      return .profiles(.init(rows: flow.profiles.map { .init(id: $0.id, name: $0.name) }, on: flow.profiles.map { flow.isIncluded($0) }))
    case .confirm, .importing, .finished:
      return .what(whatState(done: flow.stage == .finished))
    }
  }

  /// The kinds (SetupImport's rows), narrowed to what was asked for when the import was opened for some kinds only.
  private var itemRows: [SetupImportRow] {
    let rows = SetupImport.rows(flow)
    guard let preset = flow.presetTypes.map(Set.init) else { return rows }
    return rows.compactMap { row in
      let narrowed = row.types.intersection(preset)
      guard !narrowed.isEmpty else { return nil }
      var copy = row
      copy.types = narrowed
      if narrowed == [.cookies], row.types.contains(.passwords) {
        copy.id = "logins"
        copy.title = "Logins"
        copy.count = flow.summary?.succeeded.contains(.cookies) == true
          ? SetupImport.format(flow.summary?.cookies ?? 0)
          : flow.kind(of: .cookies)?.count.map(SetupImport.format)
      } else if narrowed == [.passwords], row.types.contains(.cookies) {
        copy.title = "Passwords"
        copy.count = flow.summary?.succeeded.contains(.passwords) == true
          ? SetupImport.format(flow.summary?.passwords ?? 0)
          : flow.kind(of: .passwords)?.count.map(SetupImport.format)
      }
      return copy
    }
  }

  private static func outline(_ symbol: String) -> String {
    symbol == "key.fill" ? "key.horizontal" : symbol.replacingOccurrences(of: ".fill", with: "")
  }

  private func whatState(done: Bool) -> TwinImportBody.What {
    let rows = itemRows
    let summary = flow.summary
    let importing = flow.stage == .importing
    let sourceName = flow.browser?.displayName ?? "your browser"
    let items = rows.map { row -> TwinImportBody.Item in
      let on = row.types.isSubset(of: flow.selectedTypes)
      let landed = summary?.succeeded.isDisjoint(with: row.types) == false
      let failed = done && !landed && !(summary?.failures.filter { row.types.contains($0.key) && $0.value != .unsupported }.isEmpty ?? true)
      var item = TwinImportBody.Item(id: row.id, types: row.types, symbol: done && landed ? row.symbol : Self.outline(row.symbol),
                                     badge: done && landed, title: done ? (row.landsAs ?? row.title) : row.title,
                                     landsAs: done ? nil : row.landsAs, lit: done ? landed : on, on: on, done: done)
      if done {
        if failed {
          item.trailing = "Didn’t come over"
        } else if !landed {
          item.trailing = "Left in \(sourceName)"
        } else if let count = row.count {
          item.trailing = count
          item.mono = true
        }
      } else {
        item.trailing = row.count
        item.mono = row.count != nil
        let progress = flow.progress
        if importing, on, let progress, row.types.isSubset(of: Set(progress.done)) {
          item.control = .check
        } else if importing, on, let current = progress?.current, row.types.contains(current) {
          item.control = .spinner
        } else {
          item.control = .box(on)
        }
      }
      return item
    }
    let scanning = !done && flow.scanning && rows.allSatisfy { $0.count == nil }
    return .init(done: done, scanning: scanning, items: items, hits: flow.stage == .confirm,
                 folders: done && flow.folderCount > 0 ? flow.folderCount : nil, callout: callout(done: done))
  }

  private func callout(done: Bool) -> TwinImportBody.Callout? {
    let browser = flow.browser ?? .chrome
    let hasData = importer.hasData(browser)
    if let problem = flow.problem, flow.access != .waitingForBrowserData, flow.access != .waitingForFullDiskAccess {
      let partial = flow.summary.map { !$0.succeeded.isEmpty } ?? false
      return .init(icon: "exclamationmark", title: (done || partial) ? "Not everything came over" : "Nothing came over", detail: problem.message,
                   actions: problemActions(problem), e2e: "import.problem")
    } else if flow.access == .waitingForBrowserData {
      return .init(icon: "lock.fill", title: "Dew needs access to \(browser.displayName)’s data",
                   detail: "Turn it on in System Settings › Files & Folders.", actions: waitActions(), e2e: "import.waiting")
    } else if flow.access == .waitingForFullDiskAccess {
      return .init(icon: "lock.shield.fill", title: "Waiting for Full Disk Access",
                   detail: "Turn on **Dew** in System Settings. The import goes on by itself.", actions: waitActions(), e2e: "import.waiting",
                   dragsDew: true)
    } else if done {
      return .init(icon: "checkmark", title: "\(browser.displayName) stays as it was", done: true, e2e: "import.doneCallout")
    } else if flow.access == .authorizingFolder {
      return .init(icon: "folder.fill", title: "Choose Authorize in the window that opened")
    } else if flow.access == .checking {
      return .init(icon: "lock.fill", title: "Checking access to \(browser.appName)…")
    } else if !hasData {
      return .init(icon: "exclamationmark", title: "No \(browser.displayName) data found on this Mac")
    } else if let prompt = flow.activePrompt ?? flow.upcomingPrompts.first {
      switch prompt {
      case .keychain:
        return .init(icon: "key.fill", title: "Your Mac will ask for your password", detail: "The one you unlock it with. Then click **Allow**.",
                     e2e: "import.headsUp")
      case .browserData:
        return .init(icon: "lock.fill", title: "Let Dew read \(browser.displayName)’s data", detail: "Click **Authorize** in the window that opens.",
                     e2e: "import.headsUp")
      case .fullDiskAccess:
        return .init(icon: "lock.shield.fill", title: "Let Dew read \(browser.displayName)", detail: "Click **Authorize** in the window that opens.",
                     e2e: "import.headsUp")
      }
    }
    return nil
  }

  private func problemActions(_ problem: ImportProblem) -> [TwinImportBody.Action] {
    var actions: [TwinImportBody.Action] = []
    let retryFirst = problem.kind == .folderNotAuthorized
    if retryFirst, problem.canRetry { actions.append(.init(title: "Try again", id: "retry", kind: .filled, run: .retryDeclined)) }
    if let permission = problem.settingsPermission {
      actions.append(.init(title: "Open Settings", id: "settings", kind: retryFirst ? .tinted : .filled,
                           run: permission == .keychain ? .openSettings(permission) : .allowInSettings))
    }
    if !retryFirst, problem.canRetry {
      actions.append(.init(title: "Try again", id: "retry", kind: problem.settingsPermission == nil ? .filled : .tinted, run: .retryDeclined))
    }
    if problem.canContinueWithout { actions.append(.init(title: "Continue without", id: "continue", kind: .quiet, run: .finishWithout)) }
    return actions
  }

  /// Open System Settings is the sheet's main action and Cancel its quiet one, so the callout only carries the recovery
  /// check (Try again, or Quit & Reopen once macOS holds a grant back).
  private func waitActions() -> [TwinImportBody.Action] {
    [flow.mayNeedRelaunch ? .init(title: "Quit & Reopen", id: "relaunch", kind: .tinted, run: .relaunch)
      : .init(title: "Try again", id: "retry", kind: .tinted, run: .retryWait)]
  }

  private func primarySpec() -> PrimarySpec {
    switch flow.stage {
    case .chooseBrowser:
      if orderedSources.isEmpty && !showsSigmaOS { return .init(title: "Done", disabled: false, start: false) }
      let picked = flow.browser
      return .init(title: picked.map { "Continue with \($0.displayName)" } ?? "Continue", disabled: picked == nil || continueToken != nil, start: false)
    case .profiles:
      return .init(title: "Continue", disabled: flow.includedProfiles.isEmpty, start: false)
    case .confirm:
      if flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess {
        return .init(title: "Open System Settings", disabled: false, start: false)
      }
      let hasData = flow.browser.map(importer.hasData) ?? false
      return .init(title: "Bring it over", disabled: busy || !hasData || flow.nothingSelected, start: true)
    case .importing:
      let progress = flow.progress
      let title = progress?.phase == .saving ? "Putting it in place"
        : progress?.phase == .waitingForKeychain ? "Waiting for your password"
        : progress == nil ? "Checking with your Mac"
        : "Bringing it over"
      return .init(title: title, progress: progress?.fraction ?? 0, disabled: false, start: false)
    case .finished:
      return .init(title: "Done", disabled: false, start: false)
    }
  }

  private func secondarySpecNow() -> SecondarySpec? {
    switch flow.stage {
    case .chooseBrowser:
      return orderedSources.isEmpty && !showsSigmaOS ? nil : .init(title: "Cancel", disabled: false)
    case .profiles, .confirm:
      return .init(title: "Cancel", disabled: false)
    case .importing:
      let cancelling = flow.progress?.cancelling == true
      return .init(title: cancelling ? "Stopping…" : "Stop import", disabled: cancelling)
    case .finished:
      return nil
    }
  }

  // MARK: Actions

  private func primaryAction() {
    switch flow.stage {
    case .chooseBrowser:
      if orderedSources.isEmpty && !showsSigmaOS { importer.dismiss(); return }
      isBack = false
      let token = UUID()
      continueToken = token
      refresh(motion: nil)
      Task { [weak self] in
        guard let self else { return }
        await self.importer.continueFromChooseBrowser(self.flow)
        if self.continueToken == token {
          self.continueToken = nil
          self.refresh(motion: nil)
        }
      }
    case .profiles:
      isBack = false
      importer.continueFromProfiles(flow)
    case .confirm:
      if flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess {
        importer.openSettings(for: flow.access == .waitingForFullDiskAccess ? .fullDiskAccess : .browserData)
      } else {
        importer.startImport(flow)
      }
    case .importing:
      break
    case .finished:
      importer.finishImport(flow)
    }
  }

  private func secondaryAction() {
    if flow.stage == .importing { importer.cancelImport(flow) } else { importer.dismiss() }
  }

  private func run(_ run: TwinImportBody.Run) {
    switch run {
    case .retryDeclined: importer.retryDeclined(flow)
    case .openSettings(let permission): importer.openSettings(for: permission)
    case .allowInSettings: importer.allowInSettings(flow)
    case .finishWithout: importer.finishWithoutDeclined(flow)
    case .relaunch: importer.relaunchToContinue(flow)
    case .retryWait:
      let importer = self.importer, flow = self.flow
      importer.allowAccess(flow) { importer.startImport(flow) }
    }
  }

  private func handle(_ event: TwinImportBody.Event) {
    switch event {
    case .choose(let browser):
      continueToken = nil
      importer.chooseBrowser(browser, in: flow)
      refresh(motion: nil)
    case .sigmaOS:
      importer.importLegacy()
    case .moreBrowsers:
      showsAllBrowsers = true
      // `withAppAnimation(.easeInOut(duration: 0.22)) { showsAllBrowsers = true }`.
      refresh(motion: AnimationPolicy.app(.easeInOut(duration: 0.22)))
    case .toggleProfile(let id):
      if let profile = flow.profiles.first(where: { $0.id == id }) { importer.toggleProfile(profile, in: flow) }
    case .toggleItem(let types):
      guard flow.stage == .confirm else { return }
      if types.isSubset(of: flow.selectedTypes) { flow.selectedTypes.subtract(types) } else { flow.selectedTypes.formUnion(types) }
    case .reviewFolders:
      importer.finishImport(flow)
      importer.commands.extensions?.openUnpackedExtensionsPage()
    case .run(let action):
      run(action)
    }
  }

  // MARK: Showing it

  private var shown: State?

  private func refresh(motion changeMotion: Animation?) {
    let s = state()
    guard s != shown else { return }
    let stageChanged = shown != nil && shown?.key != s.key
    shown = s
    // `.animationWrapper(.easeInOut(duration: 0.22), value: stageKey)`: every change made with the step's takes its curve.
    let motion = stageChanged ? AnimationPolicy.app(.easeInOut(duration: 0.22)) : changeMotion
    header.update(step: s.step, count: s.count, canGoBack: s.canGoBack, showsBack: s.showsBack, animation: motion)
    titleView.update(title: s.title, subtitle: "")
    showPill(s.pill, animation: motion)
    showBody(s.body, key: s.key, animation: motion)
    primary.update(title: s.primary.title, progress: s.primary.progress, action: { [weak self] in self?.primaryAction() }, animation: motion)
    primary.disabled = s.primary.disabled
    primary.setAccessibilityIdentifier(s.primary.start ? "import.start" : nil)
    showSecondary(s.secondary, animation: motion)
    needsLayout = true
  }

  private func showPill(_ state: TwinImportBrowserPill.State?, animation: Animation?) {
    guard state != pill?.state else { return }
    let old = pill
    if let state {
      let view = TwinImportBrowserPill(state: state)
      addSubview(view)
      pill = view
      if old == nil { TwinSetupTransition.insert(view, animation: animation) }
    } else {
      pill = nil
    }
    if let old {
      if state == nil { TwinSetupTransition.remove(old, animation: animation) } else { old.removeFromSuperview() }
    }
  }

  private func showBody(_ state: TwinImportBody, key: String, animation: Animation?) {
    if key == bodyKey, let body {
      body.update(state, animation: animation)
      return
    }
    let old = body
    bodyKey = key
    let view = TwinImportStageView(state: state) { [weak self] in self?.handle($0) }
    addSubview(view, positioned: .below, relativeTo: primary)
    body = view
    layoutBody()
    view.layoutSubtreeIfNeeded()
    // `.transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: isBack ? -10 : 10)), removal: .opacity))`.
    if let old {
      old.isLeaving = true
      TwinSetupTransition.remove(old, animation: animation)
      TwinSetupTransition.insert(view, animation: animation, dx: isBack ? -10 : 10)
    }
    // `Color.clear.e2eFrame("import.stage.<key>")` over the flow.
    probe?.removeFromSuperview()
    let tag = TwinSetupDecor()
    addSubview(tag)
    tag.frame = bounds
    E2EViewFramesTwin.tag(tag, "import.stage.\(key)")
    probe = tag
  }

  private func showSecondary(_ spec: SecondarySpec?, animation: Animation?) {
    guard spec != secondarySpec else { return }
    let had = secondarySpec != nil
    secondarySpec = spec
    let old = secondary
    if let spec {
      let button = TwinSetupSecondaryButton(title: spec.title, id: "import.secondary", disabled: spec.disabled) { [weak self] in self?.secondaryAction() }
      addSubview(button)
      secondary = button
      if !had { TwinSetupTransition.insert(button, animation: animation) }
    } else {
      // A focused quiet button going (Stop import as the import ends): its place is read while it's still in the footer,
      // so the focus goes on to the stop there now (Done), not to none.
      if let old { TwinSetupKeyboardLoop.focusLeaves(old, follow: true) }
      secondary = nil
    }
    if let old {
      if spec == nil { TwinSetupTransition.remove(old, animation: animation) } else { old.removeFromSuperview() }
    }
    needsLayout = true
  }

  // MARK: Layout

  /// The actions' block: the main one (40), and under it 4 pt down the quiet one (30) when there is one.
  private var footerHeight: CGFloat { secondarySpec == nil ? 40 : 40 + 4 + 30 }

  private var bodyFrame: CGRect {
    let w = bounds.width
    let top = 26 + 14 + titleView.height(width: w) + 14
    let bottom = bounds.height - footerHeight - 14
    return CGRect(x: 0, y: top, width: w, height: max(0, bottom - top))
  }

  private func layoutBody() {
    body?.frame = bodyFrame
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let hs = header.intrinsicContentSize
    header.frame = CGRect(x: 0, y: 0, width: hs.width, height: 26)
    if let pill {
      let pw = min(pill.width, max(0, w - hs.width - 8))
      pill.frame = CGRect(x: w - pw, y: 0, width: pw, height: 26)
    }
    titleView.frame = CGRect(x: 0, y: 26 + 14, width: w, height: titleView.height(width: w))
    layoutBody()
    let footerTop = bounds.height - footerHeight
    primary.frame = CGRect(x: 0, y: footerTop, width: w, height: 40)
    secondary?.frame = CGRect(x: 0, y: footerTop + 44, width: w, height: 30)
    probe?.frame = bounds
  }
}

/// The browser on steps 2–4 (`browserPill`): its icon (18 pt), 6 pt, its name (12 pt semibold), and "· 2 of 3 profiles"
/// (11.5 pt, even digits, grey) when it has several; 5 pt in on the left, 9 on the right, 26 pt high, on a capsule of
/// primary at 5.5 % with a 0.5 pt primary 8 % line.
@MainActor
final class TwinImportBrowserPill: TwinSetupDecor {
  struct State: Equatable {
    var browser: ImportBrowser
    var note: String?
    var icon: ObjectIdentifier?
    var image: NSImage?

    static func == (a: State, b: State) -> Bool { a.browser == b.browser && a.note == b.note && a.icon == b.icon }
  }

  let state: State
  private let icon: TwinSetupAppIcon
  private let name: NSTextField
  private let note: NSTextField?
  private let capsule = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let line = TwinSetupLayers.quiet(TwinStillShapeLayer())

  init(state: State) {
    self.state = state
    icon = TwinSetupAppIcon(image: state.image, size: 18, fallback: state.browser.iconFallback)
    name = TwinSetupText.line(state.browser.displayName, font: .systemFont(ofSize: 12, weight: .semibold))
    note = state.note.map {
      TwinSetupText.line("· \($0)", font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), color: .secondaryLabelColor)
    }
    super.init(frame: .zero)
    line.fillColor = nil
    line.lineWidth = 0.5
    layer?.addSublayer(capsule)
    layer?.addSublayer(line)
    addSubview(icon)
    addSubview(name)
    if let note { addSubview(note) }
    E2EViewFramesTwin.tag(self, "import.browserPill")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  var width: CGFloat {
    5 + 18 + 6 + TwinSetupText.size(name).width + (note.map { 6 + TwinSetupText.size($0).width } ?? 0) + 9
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let h = bounds.height
    capsule.frame = bounds
    capsule.path = CGPath(roundedRect: bounds, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
    capsule.fillColor = NSColor.labelColor.opacity(0.055).cgColor(in: appearance)
    line.frame = bounds
    let inner = bounds.insetBy(dx: 0.25, dy: 0.25)
    line.path = CGPath(roundedRect: inner, cornerWidth: inner.height / 2, cornerHeight: inner.height / 2, transform: nil)
    line.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    icon.frame = CGRect(x: 5, y: (h - 18) / 2, width: 18, height: 18)
    name.textColor = .labelColor
    var x: CGFloat = 5 + 18 + 6
    let room = max(0, bounds.width - 9 - x)
    let ns = TwinSetupText.size(name)
    let nw = min(ns.width, room)
    TwinSetupText.place(name, x: x, y: (h - ns.height) / 2, width: nw)
    x += nw
    if let note {
      note.textColor = .secondaryLabelColor
      let s = TwinSetupText.size(note)
      TwinSetupText.place(note, x: x + 6, y: (h - s.height) / 2, width: min(s.width, max(0, bounds.width - 9 - x - 6)))
    }
  }
}

// MARK: - The steps' bodies

/// What a step's body shows (values, so a change is seen and only what changed is redrawn).
enum TwinImportBody: Equatable {
  case chooser(Chooser)
  case profiles(Profiles)
  case what(What)

  struct Source: Equatable {
    var browser: ImportBrowser
    var title: String
    var detail: String
    var hasData: Bool
    var icon: ObjectIdentifier?
    var image: NSImage?
  }

  struct Chooser: Equatable {
    var sources: [Source]
    var sigmaOS: Bool
    var sigmaIcon: ObjectIdentifier?
    var sigmaImage: NSImage?
    var showsAll: Bool
    var picked: ImportBrowser?

    /// The rows it has: the same rows with a new pick, a browser's late count or its icon change in place, keeping the
    /// list's scroll and the row with the focus; More browsers (or another set of browsers) makes new ones.
    var shape: [String] { sources.map(\.browser.rawValue) + (sigmaOS ? ["sigmaos"] : []) + [showsAll ? "all" : "some"] }
  }

  struct ProfileRow: Equatable {
    var id: String
    var name: String
  }

  struct Profiles: Equatable {
    var rows: [ProfileRow]
    var on: [Bool]
  }

  enum Control: Equatable { case check, spinner, box(Bool) }

  struct Item: Equatable {
    var id: String
    var types: Set<ImportDataType>
    var symbol: String
    /// Landed: its badge, green (`SetupRowBadge(done: true)`); else the outline symbol.
    var badge: Bool
    var title: String
    var landsAs: String?
    var lit: Bool
    var on: Bool
    var done: Bool
    var trailing: String?
    var mono = false
    var control: Control?
  }

  enum Run: Equatable { case retryDeclined, openSettings(ImportPermission), allowInSettings, finishWithout, relaunch, retryWait }

  struct Action: Equatable {
    var title: String
    var id: String
    var kind: TwinSetupCalloutAction.Kind
    var run: Run
  }

  struct Callout: Equatable {
    var icon: String
    var title: String
    var detail: String?
    var done = false
    var actions: [Action] = []
    var e2e: String?
    /// Full Disk Access: Dew's icon to drag into the list, under the callout.
    var dragsDew = false
  }

  struct What: Equatable {
    var done: Bool
    var scanning: Bool
    var items: [Item]
    var hits: Bool
    var folders: Int?
    var callout: Callout?
  }

  /// What a click in the body asks the flow for.
  enum Event {
    case choose(ImportBrowser), sigmaOS, moreBrowsers, toggleProfile(String), toggleItem(Set<ImportDataType>), reviewFolders, run(Run)
  }
}

/// A step's body, in the room between the title and the actions. Fading out after a change of step, it takes no clicks.
@MainActor
final class TwinImportStageView: TwinSetupBox, TwinSetupLeavable {
  /// Fading out: a focus inside it is given up.
  var isLeaving = false { didSet { if isLeaving { TwinSetupKeyboardLoop.leaving(self) } } }
  private var state: TwinImportBody
  private let send: (TwinImportBody.Event) -> Void
  private var part: NSView

  init(state: TwinImportBody, send: @escaping (TwinImportBody.Event) -> Void) {
    self.state = state
    self.send = send
    part = Self.make(state, send: send, scrolledTo: 0)
    super.init(frame: .zero)
    addSubview(part)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private static func make(_ state: TwinImportBody, send: @escaping (TwinImportBody.Event) -> Void, scrolledTo: CGFloat) -> NSView {
    switch state {
    case .chooser(let chooser): return TwinImportChooserPart(state: chooser, send: send)
    case .profiles(let profiles): return TwinImportProfilesPart(state: profiles, send: send)
    case .what(let what): return TwinImportWhatPart(state: what, send: send, scrolledTo: scrolledTo)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { isLeaving ? nil : super.hitTest(point) }

  func update(_ new: TwinImportBody, animation: Animation?) {
    guard new != state else { return }
    let old = state
    state = new
    switch (old, new) {
    case (.chooser(let a), .chooser(let b)) where a.shape == b.shape:
      (part as? TwinImportChooserPart)?.update(b)
      return
    case (.profiles(let a), .profiles(let b)) where a.rows == b.rows:
      (part as? TwinImportProfilesPart)?.update(on: b.on)
      return
    case (.what, .what(let b)):
      // The same kinds: their ticks, counts, spinners and lines change in place (a spinner keeps turning, the pointer's
      // row stays lit, VoiceOver's row stays the one it was on).
      if (part as? TwinImportWhatPart)?.update(b) == true { return }
    default:
      break
    }
    let previous = part
    // What comes over keeps its scroll when its rows change (a ScrollView keeps its offset).
    let scrolledTo = (previous as? TwinImportWhatPart)?.scrolledTo ?? 0
    part = Self.make(new, send: send, scrolledTo: scrolledTo)
    addSubview(part)
    part.frame = bounds
    part.layoutSubtreeIfNeeded()
    if case .chooser = new {
      // More browsers: the list grows into every browser on the change's curve.
      TwinSetupTransition.crossfade(from: previous, to: part, animation: animation)
    } else {
      previous.removeFromSuperview()
    }
  }

  override func layout() {
    super.layout()
    for view in subviews { view.frame = bounds }
  }
}

// MARK: Step 1: pick a browser

/// The browsers (`chooserContent`): the rows (`SetupChoiceRow`: the icon at 32 pt, what it has, a radio; at 60 % with
/// nothing to bring), 10 pt apart and 1 pt in, in a list as tall as they are, giving way in a short sheet (at least 58
/// pt). With more than five, four and a "More browsers" row (the next three icons fanned) that opens them all; SigmaOS's
/// data is the last row when it's there. Nothing found: a well that says so.
@MainActor
final class TwinImportChooserPart: TwinSetupBox {
  /// Rows shown before "More browsers".
  static let shownBeforeMore = 4

  private var state: TwinImportBody.Chooser
  private let send: (TwinImportBody.Event) -> Void
  private var empty: TwinImportEmpty?
  private var list: NSScrollView?
  private let stack = TwinVStack()
  private var rowCount = 0
  private var rows: [ImportBrowser: (button: TwinSetupHostButton, row: TwinSetupChoiceRow, radio: TwinSetupRadio, icon: TwinSetupAppIcon)] = [:]
  private var sigmaIcon: TwinSetupAppIcon?

  init(state: TwinImportBody.Chooser, send: @escaping (TwinImportBody.Event) -> Void) {
    self.state = state
    self.send = send
    super.init(frame: .zero)
    let total = state.sources.count + (state.sigmaOS ? 1 : 0)
    if total == 0 {
      let view = TwinImportEmpty()
      addSubview(view)
      empty = view
      return
    }
    var views: [TwinListRow] = []
    let expanded = state.showsAll || total <= Self.shownBeforeMore + 1
    if expanded {
      views = state.sources.map { row($0) }
      if state.sigmaOS { views.append(sigmaRow()) }
    } else {
      views = state.sources.prefix(Self.shownBeforeMore).map { row($0) }
      views.append(moreRow(Array(state.sources.dropFirst(Self.shownBeforeMore))))
    }
    rowCount = views.count
    stack.inset = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
    for (k, view) in views.enumerated() { stack.add(view, spacing: k == 0 ? 0 : 10) }
    E2EViewFramesTwin.tag(stack, "import.list.rows")
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    // `.scrollIndicators(total > 5 ? .visible : .automatic)` once it shows every browser.
    scroll.autohidesScrollers = !(expanded && total > Self.shownBeforeMore + 1)
    scroll.borderType = .noBorder
    scroll.horizontalScrollElasticity = .none
    scroll.documentView = stack
    addSubview(scroll)
    E2EViewFramesTwin.tag(scroll, "import.list")
    list = scroll
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The same rows (`Chooser.shape`): what each has, its icon and the pick change in place.
  func update(_ new: TwinImportBody.Chooser) {
    for source in new.sources {
      guard let parts = rows[source.browser] else { continue }
      parts.row.detail = source.detail
      parts.row.alphaValue = source.hasData ? 1 : 0.6
      if source.icon != state.sources.first(where: { $0.browser == source.browser })?.icon { parts.icon.image = source.image }
      parts.button.setAccessibilityLabel("\(source.title), \(source.detail)")
    }
    if new.sigmaIcon != state.sigmaIcon { sigmaIcon?.image = new.sigmaImage }
    state = new
    select(new.picked)
  }

  /// The pick changed: the radios and rings change in place.
  private func select(_ picked: ImportBrowser?) {
    for (browser, parts) in rows {
      let selected = browser == picked
      parts.row.selected = selected
      parts.radio.on = selected
      parts.button.setAccessibilitySelected(selected)
    }
  }

  private func row(_ source: TwinImportBody.Source) -> TwinSetupHostButton {
    let selected = state.picked == source.browser
    let radio = TwinSetupRadio(on: selected)
    let icon = TwinSetupAppIcon(image: source.image, size: 32, fallback: source.browser.iconFallback)
    let content = TwinSetupChoiceRow(selected: selected, title: source.title, detail: source.detail, leading: icon, trailing: radio)
    content.alphaValue = source.hasData ? 1 : 0.6
    let browser = source.browser
    let button = TwinSetupHostButton(press: .signIn, child: content) { [weak self] in self?.send(.choose(browser)) }
    button.setAccessibilityLabel("\(source.title), \(source.detail)")
    button.setAccessibilitySelected(selected)
    E2EViewFramesTwin.tag(button, "import.row.\(browser.rawValue)")
    rows[browser] = (button, content, radio, icon)
    return button
  }

  private func sigmaRow() -> TwinSetupHostButton {
    let icon = TwinSetupAppIcon(image: state.sigmaImage, size: 32, fallback: "sum")
    sigmaIcon = icon
    let content = TwinSetupChoiceRow(title: "SigmaOS", detail: "Workspaces, locked pages and bookmarks", leading: icon,
                                     trailing: TwinSetupSymbol("chevron.right", pointSize: 11, weight: .semibold, color: .secondaryLabelColor, frameWidth: 18))
    let button = TwinSetupHostButton(press: .signIn, child: content) { [weak self] in self?.send(.sigmaOS) }
    button.setAccessibilityLabel("SigmaOS, Workspaces, locked pages and bookmarks")
    E2EViewFramesTwin.tag(button, "import.row.sigmaos")
    return button
  }

  /// "Zen, Brave, Firefox and 4 more": as many names as fit the row's line.
  static func moreCaption(_ names: [String]) -> String {
    for shown in stride(from: min(4, names.count), through: 1, by: -1) {
      let rest = names.count - shown
      let caption = names.prefix(shown).joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
      if caption.count <= 38 { return caption }
    }
    return "\(names.count) more"
  }

  private func moreRow(_ rest: [TwinImportBody.Source]) -> TwinSetupHostButton {
    var names = rest.map(\.title)
    if state.sigmaOS { names.append("SigmaOS") }
    var images = rest.prefix(3).map(\.image)
    if images.count < 3, state.sigmaOS { images.append(state.sigmaImage) }
    let caption = Self.moreCaption(names)
    let content = TwinSetupChoiceRow(title: "More browsers", detail: caption, leading: TwinSetupIconCluster(images: images),
                                     trailing: TwinSetupSymbol("chevron.right", pointSize: 11, weight: .semibold, color: .secondaryLabelColor, frameWidth: 18))
    let button = TwinSetupHostButton(press: .signIn, child: content) { [weak self] in self?.send(.moreBrowsers) }
    button.setAccessibilityLabel("More browsers, \(caption)")
    E2EViewFramesTwin.tag(button, "import.moreBrowsers")
    return button
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    if let empty {
      empty.frame = CGRect(x: 0, y: 0, width: w, height: empty.height(width: w))
    }
    guard let list else { return }
    // `.frame(minHeight: min(content, 58), maxHeight: content)`: as tall as its rows, giving way to the room left.
    let content = CGFloat(rowCount) * 56 + CGFloat(max(0, rowCount - 1)) * 10 + 2
    let h = min(content, max(min(content, 58), bounds.height))
    list.frame = CGRect(x: 0, y: 0, width: w, height: h)
    let dw = list.contentSize.width
    stack.frame = CGRect(x: 0, y: 0, width: dw, height: stack.height(width: dw))
  }
}

/// No browser found (`emptyBrowsersView`): "No supported browsers found" (13.5 pt semibold) over what to do (12 pt grey,
/// 2 pt line spacing), 6 pt apart, 14 pt in, in the list's well.
@MainActor
final class TwinImportEmpty: TwinSetupBox {
  private let well = TwinSetupListWell()
  private let title = TwinSetupText.line("No supported browsers found", font: .systemFont(ofSize: 13.5, weight: .semibold))
  private let detail = TwinSetupText.wrapping("Install a supported browser on this Mac to bring over your tabs, bookmarks, passwords, and history.",
                                              font: .systemFont(ofSize: 12), color: .secondaryLabelColor, lineSpacing: 2)

  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(well)
    addSubview(title)
    addSubview(detail)
    E2EViewFramesTwin.tag(self, "import.empty")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat {
    14 + TwinSetupText.size(title).height + 6 + TwinSetupText.height(detail, width: max(0, width - 28)) + 14
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    title.textColor = .labelColor
    let w = max(0, bounds.width - 28)
    let ts = TwinSetupText.size(title)
    TwinSetupText.place(title, x: 14, y: 14, width: min(w, ts.width))
    TwinSetupText.place(detail, x: 14, y: 14 + ts.height + 6, width: w, height: TwinSetupText.height(detail, width: w))
  }
}

// MARK: Step 2: pick your profiles

/// The profiles (`profilesContent`): 42 pt rows in the list's well (r12, clipped), as tall as they are, giving way in a
/// short sheet (at least one row), scrolling with no system scroller, settling on a row (`.viewAligned`), with the sheet's
/// own thin bar (`TwinImportScrollIndicator`) while it overflows.
@MainActor
final class TwinImportProfilesPart: TwinSetupBox {
  static let rowHeight: CGFloat = 42

  private let box = TwinSetupBox()
  private let well = TwinSetupListWell()
  private let clip = TwinSetupBox()
  private let scroll = TwinSetupSnappingScrollView(rowHeight: TwinImportProfilesPart.rowHeight)
  private let stack = TwinVStack()
  private let indicator = TwinImportScrollIndicator()
  private let items: [TwinImportProfileRow]

  init(state: TwinImportBody.Profiles, send: @escaping (TwinImportBody.Event) -> Void) {
    items = zip(state.rows, state.on).enumerated().map { index, pair in
      let (row, on) = pair
      let item = TwinImportProfileRow(name: row.name, on: on, last: index == state.rows.count - 1) { send(.toggleProfile(row.id)) }
      E2EViewFramesTwin.tag(item, "import.profile.\(row.name)")
      item.focusKey = "import.profile#\(row.id)"  // by id: two profiles can share a name
      return item
    }
    super.init(frame: .zero)
    addSubview(box)
    box.addSubview(well)
    box.addSubview(clip)
    clip.layer?.masksToBounds = true
    clip.layer?.cornerRadius = 12
    clip.layer?.cornerCurve = .continuous
    for item in items { stack.add(item, spacing: 0) }
    scroll.documentView = stack
    clip.addSubview(scroll)
    box.addSubview(indicator)
    E2EViewFramesTwin.tag(box, "import.profiles")
    scroll.onScroll = { [weak self] in self?.placeIndicator() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(on: [Bool]) {
    for (item, on) in zip(items, on) { item.on = on }
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let total = CGFloat(items.count) * Self.rowHeight
    // `.frame(minHeight: min(total, 42), maxHeight: total)`.
    let h = min(total, max(min(total, Self.rowHeight), bounds.height))
    box.frame = CGRect(x: 0, y: 0, width: w, height: h)
    well.frame = box.bounds
    clip.frame = box.bounds
    scroll.frame = box.bounds
    scroll.verticalScrollElasticity = total > h + 0.5 ? .allowed : .none
    stack.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: total)
    indicator.frame = box.bounds
    placeIndicator()
  }

  private func placeIndicator() {
    indicator.place(offset: scroll.contentView.bounds.minY, content: CGFloat(items.count) * Self.rowHeight, visible: scroll.contentView.bounds.height)
  }
}

/// One profile (`profileRow`): its person symbol (16 pt, grey, 20 wide), 10 pt, its name (13.5 pt medium, one line, cut in
/// the middle), then the 15 pt tick; 12 pt in on the left, 16 on the right, 42 pt high, a hairline under it (primary at 6
/// %, 42 pt in) unless it's the last; at 55 % while it's off. A `.dewPlain` button.
@MainActor
final class TwinImportProfileRow: TwinSetupButton {
  private let line = TwinSetupBox()
  private let symbol = TwinSetupSymbol("person.crop.circle", pointSize: 16, weight: .regular, color: .secondaryLabelColor, frameWidth: 20)
  private let nameLabel: NSTextField
  private let checkbox: TwinSetupCheckbox
  private let divider = TwinSetupLayers.quiet(TwinStillLayer())
  private let last: Bool

  var on: Bool {
    didSet {
      guard on != oldValue else { return }
      checkbox.on = on
      line.alphaValue = on ? 1 : 0.55
      setAccessibilityValue(on ? "On" : "Off")
    }
  }

  init(name: String, on: Bool, last: Bool, action: @escaping () -> Void) {
    self.on = on
    self.last = last
    nameLabel = TwinSetupText.line(name, font: .systemFont(ofSize: 13.5, weight: .medium))
    nameLabel.lineBreakMode = .byTruncatingMiddle
    checkbox = TwinSetupCheckbox(on: on, size: 15)
    super.init(press: .plain, action: action)
    line.alphaValue = on ? 1 : 0.55
    addSubview(line)
    for view in [symbol, nameLabel, checkbox] as [NSView] { line.addSubview(view) }
    layer?.addSublayer(divider)
    setAccessibilityLabel(name)
    setAccessibilityValue(on ? "On" : "Off")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { TwinImportProfilesPart.rowHeight }

  override func layout() {
    super.layout()
    line.frame = bounds
    nameLabel.textColor = .labelColor
    let h = bounds.height
    let ss = symbol.intrinsicContentSize
    symbol.frame = CGRect(x: 12, y: (h - ss.height) / 2, width: 20, height: ss.height)
    let boxX = bounds.width - 16 - 15
    checkbox.frame = CGRect(x: boxX, y: (h - 15) / 2, width: 15, height: 15)
    // The name, then the stack's 10, the spacer's 8 and 10 again before the tick.
    let x: CGFloat = 12 + 20 + 10
    let ns = TwinSetupText.size(nameLabel)
    TwinSetupText.place(nameLabel, x: x, y: (h - ns.height) / 2, width: min(ns.width, max(0, boxX - 10 - 8 - 10 - x)))
    divider.isHidden = last
    divider.frame = CGRect(x: 42, y: h - 0.5, width: max(0, bounds.width - 42), height: 0.5)
    divider.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
  }
}

/// The sheet's own scroll bar (`modalScrollIndicator`), over a list that overflows: a 4 pt capsule (primary at 22 %), 4 pt
/// in from the right, on a track 6 pt short of each end, as long as the share shown (at least 20 % and 24 pt), as far down
/// as the list is scrolled. Never hit.
@MainActor
final class TwinImportScrollIndicator: TwinSetupDecor {
  private let thumb = TwinSetupLayers.quiet(TwinStillLayer())

  override init(frame: NSRect) {
    super.init(frame: frame)
    layer?.addSublayer(thumb)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func place(offset: CGFloat, content: CGFloat, visible: CGFloat) {
    guard content > visible + 2, visible > 20 else {
      thumb.isHidden = true
      return
    }
    thumb.isHidden = false
    let trackInset: CGFloat = 6
    let track = max(20, visible - trackInset * 2)
    let ratio = min(1, max(0.2, visible / max(1, content)))
    let length = max(24, track * ratio)
    let progress = min(1, max(0, offset / max(1, content - visible)))
    thumb.frame = CGRect(x: bounds.width - 4 - 4, y: (bounds.height - track) / 2 + progress * (track - length), width: 4, height: length)
    thumb.cornerRadius = 2
    thumb.backgroundColor = NSColor.labelColor.opacity(0.22).cgColor(in: effectiveAppearance)
  }
}

// MARK: Steps 3 and 4: what comes over, all moved in

/// What comes over and All moved in (`whatComesOverContent`, `allMovedInContent`): the kinds in their well, on the last
/// step the folders' row 10 pt under it, then the callout 12 pt (10 on the last step) under that, all in the room left,
/// scrolling as one with the sheet's own thin bar when it doesn't fit (a short window, a tall permission guide). The same
/// kinds change in place (`update`): SwiftUI's `ForEach` keeps each row by its id, so a tick, a count or the kind being
/// read changes that row, not the list.
@MainActor
final class TwinImportWhatPart: TwinSetupBox {
  private var state: TwinImportBody.What
  private let send: (TwinImportBody.Event) -> Void
  private let scroll = TwinSetupScrollView()
  private let stack = TwinVStack()
  private let indicator = TwinImportScrollIndicator()
  private let well: TwinImportItems
  private var rows: [TwinImportItemRow]
  /// The folders' row and the callout as made, kept while what they show stays the same (a focus on them stays).
  private var foldersRow: (count: Int, view: TwinImportFoldersRow)?
  private var calloutView: (state: TwinImportBody.Callout, view: TwinListRow)?
  private var pendingScroll: CGFloat?

  var scrolledTo: CGFloat { scroll.contentView.bounds.minY }

  init(state: TwinImportBody.What, send: @escaping (TwinImportBody.Event) -> Void, scrolledTo: CGFloat) {
    self.state = state
    self.send = send
    pendingScroll = scrolledTo > 0 ? scrolledTo : nil
    rows = state.items.enumerated().map { index, item in Self.row(item, last: index == state.items.count - 1, hits: state.hits, send: send) }
    well = TwinImportItems(scanning: state.scanning, items: rows)
    super.init(frame: .zero)
    E2EViewFramesTwin.tag(well, "import.items")
    stack.items = [TwinVStack.Item(view: well, spacing: 0)] + tail(state)
    scroll.documentView = stack
    addSubview(scroll)
    addSubview(indicator)
    scroll.onScroll = { [weak self] in self?.placeIndicator() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private static func row(_ item: TwinImportBody.Item, last: Bool, hits: Bool, send: @escaping (TwinImportBody.Event) -> Void) -> TwinImportItemRow {
    let row = TwinImportItemRow(state: item, last: last) { send(.toggleItem(item.types)) }
    row.allowsHits = hits
    E2EViewFramesTwin.tag(row, "import.item.\(item.id)")
    return row
  }

  /// The count's spinner gone or still there, the same step: each kind still listed keeps its row (SwiftUI's `ForEach`
  /// by id), taking its new state, a kind gone takes its row with it (Extensions once its installs failed) and a new one
  /// gets one; the folders' row and the callout are made again only when they changed. False: the part has to be made
  /// again.
  func update(_ new: TwinImportBody.What) -> Bool {
    guard new.scanning == state.scanning, new.done == state.done else { return false }
    let old = state
    state = new
    let byID = Dictionary(zip(old.items.map(\.id), rows), uniquingKeysWith: { first, _ in first })
    let send = self.send
    let next = new.items.enumerated().map { index, item -> TwinImportItemRow in
      let last = index == new.items.count - 1
      guard let row = byID[item.id] else { return Self.row(item, last: last, hits: new.hits, send: send) }
      row.update(item)
      row.action = { send(.toggleItem(item.types)) }
      row.last = last
      row.allowsHits = new.hits
      return row
    }
    if !next.elementsEqual(rows, by: ===) {
      rows = next
      well.set(items: next)
      stack.needsLayout = true
    }
    if new.folders != old.folders || new.callout != old.callout {
      stack.items = [TwinVStack.Item(view: well, spacing: 0)] + tail(new)
    }
    needsLayout = true
    return true
  }

  /// Under the kinds: the folders' row, then the callout (with Dew's icon to drag under it for Full Disk Access); each
  /// one kept as it was while what it shows is the same.
  private func tail(_ state: TwinImportBody.What) -> [TwinVStack.Item] {
    var items: [TwinVStack.Item] = []
    let send = self.send
    if let folders = state.folders {
      let row: TwinImportFoldersRow
      if let kept = foldersRow, kept.count == folders {
        row = kept.view
      } else {
        row = TwinImportFoldersRow(count: folders) { send(.reviewFolders) }
        E2EViewFramesTwin.tag(row, "import.extensions.folders")
      }
      foldersRow = (folders, row)
      items.append(.init(view: row, spacing: 10))
    } else {
      foldersRow = nil
    }
    if let c = state.callout, let kept = calloutView, kept.state == c {
      items.append(.init(view: kept.view, spacing: state.done ? 10 : 12))
    } else if let c = state.callout {
      let callout = TwinSetupPromptCallout(icon: c.icon, title: c.title, detail: c.detail, done: c.done,
                                           actions: c.actions.map { action in
                                             TwinSetupCalloutAction(title: action.title, id: action.id, kind: action.kind) { send(.run(action.run)) }
                                           })
      let spacing: CGFloat = state.done ? 10 : 12
      if c.dragsDew {
        let group = TwinVStack()
        group.add(callout, spacing: 0)
        group.add(TwinImportDragTile(), spacing: 8)
        if let id = c.e2e { E2EViewFramesTwin.tag(group, id) }
        calloutView = (c, group)
        items.append(.init(view: group, spacing: spacing))
      } else {
        if let id = c.e2e { E2EViewFramesTwin.tag(callout, id) }
        calloutView = (c, callout)
        items.append(.init(view: callout, spacing: spacing))
      }
    } else {
      calloutView = nil
    }
    return items
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    let w = scroll.contentSize.width
    let h = stack.height(width: w)
    stack.frame = CGRect(x: 0, y: 0, width: w, height: h)
    // `.scrollBounceBehavior(.basedOnSize)`: a bounce only when it doesn't fit.
    scroll.verticalScrollElasticity = h > bounds.height + 0.5 ? .allowed : .none
    if let y = pendingScroll {
      pendingScroll = nil
      scroll.contentView.scroll(to: CGPoint(x: 0, y: min(y, max(0, h - bounds.height))))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    indicator.frame = bounds
    placeIndicator()
  }

  private func placeIndicator() {
    indicator.place(offset: scroll.contentView.bounds.minY, content: stack.frame.height, visible: scroll.contentView.bounds.height)
  }
}

/// The kinds' well (`itemsWell`), 3 pt in above and below: the rows (34 pt), or a small spinner 112 pt high while the
/// browser is still being counted.
@MainActor
final class TwinImportItems: TwinSetupBox {
  private let well = TwinSetupListWell()
  private var items: [TwinImportItemRow]
  private let spinner: NSProgressIndicator?

  init(scanning: Bool, items: [TwinImportItemRow]) {
    self.items = scanning ? [] : items
    if scanning {
      let indicator = NSProgressIndicator()
      indicator.style = .spinning
      indicator.controlSize = .small
      indicator.isIndeterminate = true
      indicator.sizeToFit()
      indicator.startAnimation(nil)
      spinner = indicator
    } else {
      spinner = nil
    }
    super.init(frame: .zero)
    addSubview(well)
    if let spinner { addSubview(spinner) }
    for item in self.items { addSubview(item) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The rows now (the ones kept stay, a gone one leaves, a new one joins); not while the spinner shows.
  func set(items new: [TwinImportItemRow]) {
    guard spinner == nil else { return }
    for row in items where !new.contains(where: { $0 === row }) { row.removeFromSuperview() }
    // A new one goes in after the row before it, so the views stay in the list's order (Tab's).
    var previous: NSView = well
    for row in new {
      if row.superview !== self { addSubview(row, positioned: .above, relativeTo: previous) }
      previous = row
    }
    items = new
    needsLayout = true
  }

  override func height(width: CGFloat) -> CGFloat {
    (spinner != nil ? 112 : CGFloat(items.count) * 34) + 6
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    if let spinner {
      let s = spinner.frame.size
      spinner.frame = CGRect(x: (bounds.width - s.width) / 2, y: 3 + (112 - s.height) / 2, width: s.width, height: s.height)
    }
    for (k, item) in items.enumerated() { item.frame = CGRect(x: 0, y: 3 + CGFloat(k) * 34, width: bounds.width, height: 34) }
  }
}

/// One kind (`itemRow`): its outline symbol (14 pt medium grey, 20 wide), or once it landed its green badge; 10 pt; its
/// name (13 pt semibold) with Dew's word after an arrow (9 pt bold, tertiary; 13 pt grey), or, done, Dew's word alone;
/// then its count (12 pt, even digits, grey) and 10 pt on the tick (15 pt, 2 pt in), the spinner on the kind being read
/// or a green check on one read; done, what happened instead. 12 pt in on the left, 16 on the right, 34 pt high, a
/// hairline under it (primary at 6 %, 42 pt in) unless it's the last; at 52 % unless it's on (done: unless it landed). A
/// `.dewPlain` button that takes clicks only while the kinds can be picked. A new state changes its parts in place: a
/// spinner still on this kind keeps turning, a tick flips. VoiceOver hears its name, Dew's word and what's on the right
/// (its count, or done, what happened: `.accessibilityElement(children: .combine)`), then On or Off.
@MainActor
final class TwinImportItemRow: TwinSetupButton {
  private(set) var state: TwinImportBody.Item
  private let line = TwinSetupBox()
  private var leading: NSView
  private let titleLabel: NSTextField
  private let arrow = TwinSetupSymbol("arrow.right", pointSize: 9, weight: .bold, color: .tertiaryLabelColor)
  private let landsLabel = TwinSetupText.line("", font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
  private let trailingLabel = TwinSetupText.line("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
  private var control: NSView?
  private let divider = TwinSetupLayers.quiet(TwinStillLayer())
  /// The last row has no hairline under it.
  var last: Bool { didSet { if last != oldValue { needsLayout = true } } }

  init(state: TwinImportBody.Item, last: Bool, action: @escaping () -> Void) {
    self.state = state
    self.last = last
    leading = Self.leading(state)
    titleLabel = TwinSetupText.line(state.title, font: .systemFont(ofSize: 13, weight: .semibold))
    control = Self.control(state.control)
    super.init(press: .plain, action: action)
    addSubview(line)
    for view in [leading, titleLabel, arrow, landsLabel, trailingLabel, control].compactMap({ $0 }) { line.addSubview(view) }
    layer?.addSublayer(divider)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private static func leading(_ state: TwinImportBody.Item) -> NSView {
    state.badge ? TwinSetupRowBadge(symbol: state.symbol, done: true)
      : TwinSetupSymbol(state.symbol, pointSize: 14, weight: .medium, color: .secondaryLabelColor, frameWidth: 20)
  }

  private static func control(_ control: TwinImportBody.Control?) -> NSView? {
    switch control {
    case .check?:
      return TwinSetupSymbol("checkmark.circle.fill", pointSize: 15, color: .systemGreen)
    case .spinner?:
      let indicator = NSProgressIndicator()
      indicator.style = .spinning
      indicator.controlSize = .mini
      indicator.isIndeterminate = true
      indicator.sizeToFit()
      indicator.startAnimation(nil)
      return indicator
    case .box(let on)?:
      return TwinSetupCheckbox(on: on, size: 15)
    case nil:
      return nil
    }
  }

  /// Its new state: only what changed is touched.
  func update(_ new: TwinImportBody.Item) {
    guard new != state else { return }
    let old = state
    state = new
    if new.badge != old.badge || new.symbol != old.symbol {
      let view = Self.leading(new)
      line.replaceSubview(leading, with: view)
      leading = view
    }
    switch (old.control, new.control) {
    case (.box?, .box(let on)?):
      (control as? TwinSetupCheckbox)?.on = on
    case (.spinner?, .spinner?), (.check?, .check?), (nil, nil):
      break
    default:
      let view = Self.control(new.control)
      control?.removeFromSuperview()
      if let view { line.addSubview(view) }
      control = view
    }
    titleLabel.stringValue = new.title
    apply()
    needsLayout = true
  }

  /// The labels, the dimming and what VoiceOver hears, from `state`.
  private func apply() {
    arrow.isHidden = state.landsAs == nil
    landsLabel.isHidden = state.landsAs == nil
    landsLabel.stringValue = state.landsAs ?? ""
    trailingLabel.isHidden = state.trailing == nil
    trailingLabel.stringValue = state.trailing ?? ""
    trailingLabel.font = state.mono ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
    line.alphaValue = state.lit ? 1 : 0.52
    setAccessibilityLabel([state.title, state.landsAs, state.trailing].compactMap { $0 }.joined(separator: ", "))
    setAccessibilityValue(state.done ? "" : state.on ? "On" : "Off")
  }

  override func height(width: CGFloat) -> CGFloat { 34 }

  override func layout() {
    super.layout()
    line.frame = bounds
    titleLabel.textColor = .labelColor
    let h = bounds.height
    if leading is TwinSetupRowBadge {
      leading.frame = CGRect(x: 12 + 1, y: (h - 18) / 2, width: 18, height: 18)
    } else {
      let ls = leading.intrinsicContentSize
      leading.frame = CGRect(x: 12, y: (h - ls.height) / 2, width: 20, height: ls.height)
    }
    // From the right: the tick (15, 2 pt in), 10, the count; or, done, its line.
    var right = bounds.width - 16
    if let control {
      let size: CGFloat = 15
      let s = control is NSProgressIndicator ? control.frame.size : CGSize(width: size, height: size)
      control.frame = CGRect(x: right - size + (size - s.width) / 2, y: (h - s.height) / 2, width: s.width, height: s.height)
      right -= size + 2
    }
    if !trailingLabel.isHidden {
      if control != nil { right -= 10 }
      let s = TwinSetupText.size(trailingLabel)
      TwinSetupText.place(trailingLabel, x: right - s.width, y: (h - s.height) / 2, width: s.width)
      right -= s.width
    }
    // The spacer's 6 and the stack's 10 either side of it.
    let titleRight = right - 10 - 6 - 10
    var x: CGFloat = 12 + 20 + 10
    let ns = TwinSetupText.size(titleLabel)
    let shows = state.landsAs != nil
    let a = shows ? arrow.intrinsicContentSize : .zero
    let ds = shows ? TwinSetupText.size(landsLabel) : .zero
    var nameWidth = min(ns.width, max(0, titleRight - x))
    var landsWidth: CGFloat = 0
    if shows {
      // Short of room, the shorter text keeps up to half of what's left after the arrow, the other the rest.
      let room = max(0, titleRight - x - 5 - a.width - 5)
      if ns.width + ds.width <= room {
        nameWidth = ns.width
        landsWidth = ds.width
      } else if ns.width <= ds.width {
        nameWidth = min(ns.width, room / 2)
        landsWidth = room - nameWidth
      } else {
        landsWidth = min(ds.width, room / 2)
        nameWidth = room - landsWidth
      }
    }
    TwinSetupText.place(titleLabel, x: x, y: (h - ns.height) / 2, width: nameWidth)
    x += nameWidth
    if shows {
      arrow.frame = CGRect(x: x + 5, y: (h - a.height) / 2, width: a.width, height: a.height)
      x = arrow.frame.maxX + 5
      TwinSetupText.place(landsLabel, x: x, y: (h - ds.height) / 2, width: landsWidth)
    }
    divider.isHidden = last
    divider.frame = CGRect(x: 42, y: h - 0.5, width: max(0, bounds.width - 42), height: 0.5)
    divider.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
  }
}

/// "2 extensions from folders · Review ›" (`foldersRow`): the folder (14 pt medium grey, 20 wide), 10 pt, the line (13 pt
/// semibold), then "Review" (12 pt semibold) and a chevron (10 pt bold) 3 pt after it in the accent; 12 pt in on the left,
/// 16 on the right, 38 pt high, in the list's well. Pressed as the setup's rows; it opens `dew://unpacked-extensions`.
@MainActor
final class TwinImportFoldersRow: TwinSetupButton {
  private let well = TwinSetupListWell()
  private let symbol = TwinSetupSymbol("folder", pointSize: 14, weight: .medium, color: .secondaryLabelColor, frameWidth: 20)
  private let label: NSTextField
  private let review = TwinSetupText.line("Review", font: .systemFont(ofSize: 12, weight: .semibold), color: TwinSetupColors.accent)
  private let chevron = TwinSetupSymbol("chevron.right", pointSize: 10, weight: .bold, color: TwinSetupColors.accent)

  init(count: Int, action: @escaping () -> Void) {
    let text = "\(count) extension\(count == 1 ? "" : "s") from folders"
    label = TwinSetupText.line(text, font: .systemFont(ofSize: 13, weight: .semibold))
    super.init(press: .signIn, action: action)
    for view in [well, symbol, label, review, chevron] as [NSView] { addSubview(view) }
    setAccessibilityLabel("\(text), Review")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { 38 }

  override func layout() {
    super.layout()
    well.frame = bounds
    label.textColor = .labelColor
    review.textColor = TwinSetupColors.accent
    let h = bounds.height
    let ss = symbol.intrinsicContentSize
    symbol.frame = CGRect(x: 12, y: (h - ss.height) / 2, width: 20, height: ss.height)
    let cs = chevron.intrinsicContentSize
    chevron.frame = CGRect(x: bounds.width - 16 - cs.width, y: (h - cs.height) / 2, width: cs.width, height: cs.height)
    let rs = TwinSetupText.size(review)
    TwinSetupText.place(review, x: chevron.frame.minX - 3 - rs.width, y: (h - rs.height) / 2, width: rs.width)
    let x: CGFloat = 12 + 20 + 10
    let ls = TwinSetupText.size(label)
    TwinSetupText.place(label, x: x, y: (h - ls.height) / 2, width: min(ls.width, max(0, review.frame.minX + 2 - 10 - x)))
  }
}

/// Under Full Disk Access's callout: Dew's icon (28 pt) to drag into the list, with its tip, and "Not in the list? Drag
/// this icon into it." (11.5 pt grey, wrapping) 10 pt after it; 10 pt in at the sides, 8 above and below, in the well.
@MainActor
final class TwinImportDragTile: TwinSetupBox {
  private let well = TwinSetupListWell()
  private let icon = TwinImportIconDrag()
  private let label = TwinSetupText.wrapping("Not in the list? Drag this icon into it.", font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor)
  private var tip: TwinToolTip?

  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(well)
    addSubview(icon)
    addSubview(label)
    tip = TwinToolTip(on: icon, app: nil, text: { "Drag into the Full Disk Access list" })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 20 - 28 - 10) }

  override func height(width: CGFloat) -> CGFloat {
    max(28, TwinSetupText.height(label, width: textWidth(width))) + 16
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    let h = bounds.height
    icon.frame = CGRect(x: 10, y: (h - 28) / 2, width: 28, height: 28)
    let w = textWidth(bounds.width)
    let lh = TwinSetupText.height(label, width: w)
    TwinSetupText.place(label, x: 10 + 28 + 10, y: (h - lh) / 2, width: w, height: lh)
  }
}

/// Dew's icon, dragged as its bundle's file (`.onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) }`).
@MainActor
final class TwinImportIconDrag: NSView, NSDraggingSource {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.contentsGravity = .resizeAspect
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    layer?.contents = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).layerContents(forContentsScale: scale)
    layer?.contentsScale = scale
  }

  override var mouseDownCanMoveWindow: Bool { false }
  // Pointer action: permission-drag
  override func mouseDown(with event: NSEvent) {}

  // Pointer action: permission-drag
  override func mouseDragged(with event: NSEvent) {
    let url = Bundle.main.bundleURL
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
    // Pointer action: permission-drag
    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : []
  }
}

// MARK: - Safari's folder panel

/// The guide on Safari's folder panel (Import/ImportFolderGuide.swift's `ImportFolderGuide`, in AppKit; `ImportFolderPanel`):
/// the permission guide's strip (its card, accent arrow and "1 of 2" dots) in a window of its own, a child of the panel's,
/// under its Authorize button with the arrow at its right end, up at the button's centre. The panel is drawn by macOS's
/// panel service, but its window is Dew's, so the strip moves with it by itself; it's placed again when the panel resizes
/// or moves, and goes inside the panel's bottom edge, pointing down, when the screen has no room below. It follows the
/// panel's appearance and goes with the panel, however that closes.
@MainActor
final class TwinImportFolderGuide {
  private let strip = PermissionGuidePanel()
  private weak var panel: NSWindow?
  private var observers: [NSObjectProtocol] = []
  private let line: String
  private let step: (index: Int, count: Int)?
  private let palette: Palette?

  /// `line`: what Authorize does ("Click **Authorize** to import your bookmarks and history").
  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {
    self.line = line
    self.step = step
    self.palette = palette
  }

  /// Docks under `panel` (once it's up).
  func show(on panel: NSWindow) {
    self.panel = panel
    strip.appearance = panel.effectiveAppearance
    strip.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    place()
    panel.addChildWindow(strip, ordered: .above)
    // A move takes the strip along by itself; placed again in case it now needs to go inside (or back below).
    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      })
    }
  }

  /// Gone with the panel.
  func remove() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    panel?.removeChildWindow(strip)
    strip.orderOut(nil)
  }

  /// Gap between the panel and the strip below it; inset from the panel's edges.
  private static let gap: CGFloat = 10, inset: CGFloat = 8
  /// The panel's button row: a strip inside the panel sits just above it.
  private static let buttonRow: CGFloat = 56
  /// The Authorize button's centre, from the panel's right edge (macOS 26's open panel), and the arrow's, from the
  /// strip's (its padding and half its width): the arrow goes right under (or over) the button.
  private static let authorizeCentre: CGFloat = 65, arrowCentre: CGFloat = 14 + 11

  /// Under Authorize, a gap below the panel, the arrow under the button's centre; with no room on the screen below,
  /// inside the panel just above its buttons, pointing down at them. As wide as its line on one line, unless the panel
  /// is narrower.
  private func place() {
    guard let panel else { return }
    let maxWidth = panel.frame.width - 2 * Self.inset
    let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
    let below = panel.frame.minY - Self.gap
    let down = visible.map { below - size(width: nil, pointsDown: false).height < $0.minY } ?? false
    var size = size(width: nil, pointsDown: down)
    if size.width > maxWidth { size = self.size(width: maxWidth, pointsDown: down) }
    let maxX = min(panel.frame.maxX - Self.authorizeCentre + Self.arrowCentre, panel.frame.maxX - Self.inset)
    let x = max(maxX - size.width, panel.frame.minX + Self.inset)
    let y = down ? panel.frame.minY + Self.buttonRow : below - size.height
    strip.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
  }

  /// The strip's size at `width` (nil: its line on one line), its view set up for it.
  private func size(width: CGFloat?, pointsDown: Bool) -> NSSize {
    let view: TwinImportFolderGuideView
    if let existing = strip.contentView as? TwinImportFolderGuideView {
      view = existing
    } else {
      view = TwinImportFolderGuideView(line: line, step: step, palette: palette)
      strip.contentView = view
    }
    view.width = width
    view.pointsDown = pointsDown
    return view.fittingSize
  }
}

/// The strip's look (ImportFolderGuide.swift's `ImportFolderGuideView`, in AppKit; `PermissionGuideView`'s card): one line
/// (13.5 pt, primary), the folder's step, and the accent arrow at Authorize on the right (`HStack(spacing: 9)`, at least
/// 6 pt between the line and what follows), 14 pt in at the sides and 12 above and below, on the window background (r16,
/// a primary 12 % edge inside it). `width` nil: as wide as the line on one line.
@MainActor
final class TwinImportFolderGuideView: NSView {
  private let line: String
  private let step: (index: Int, count: Int)?
  private let palette: Palette?
  private let label: NSTextField
  private let dots: TwinStepDots?
  private var arrow: TwinNudgingArrow?
  private let fill = TwinSetupLayers.quiet(TwinStillLayer())
  private let edge = TwinSetupLayers.quiet(TwinStillShapeLayer())
  var width: CGFloat? { didSet { if width != oldValue { needsLayout = true } } }
  var pointsDown = false { didSet { if pointsDown != oldValue || arrow == nil { makeArrow() } } }

  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {
    self.line = line
    self.step = step
    self.palette = palette
    label = TwinPermissionGuideContent.wrapping(TwinPermissionGuideContent.markdown(line, size: 13.5, color: .labelColor))
    dots = step.map { TwinStepDots(index: $0.index, count: $0.count, accent: palette?.accent ?? .accentMain) }
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerRadius = 16
    layer?.cornerCurve = .continuous
    edge.fillColor = nil
    edge.lineWidth = 1
    edge.zPosition = 10
    layer?.addSublayer(fill)
    layer?.addSublayer(edge)
    TwinAccessibility.setIdentifier("importFolderGuide.line", on: label)
    addSubview(label)
    if let dots { addSubview(dots) }
    makeArrow()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("importFolderGuide")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func makeArrow() {
    arrow?.removeFromSuperview()
    let arrow = TwinNudgingArrow(accent: palette?.accent ?? .accentMain, reduceMotion: TwinPermissionGuideContent.reduceMotion, pointsDown: pointsDown)
    addSubview(arrow)
    self.arrow = arrow
    needsLayout = true
  }

  /// After the line: 9, the spacer (6 at least), 9, the dots and 9, the arrow.
  private var trailing: CGFloat { 9 + 6 + 9 + (dots.map { $0.fittingSize.width + 9 } ?? 0) + TwinNudgingArrow.size.width }

  private func textWidth(_ total: CGFloat?) -> CGFloat {
    let natural = TwinPermissionGuideContent.naturalWidth(label)
    guard let total else { return natural }
    return max(0, min(natural, total - 28 - trailing))
  }

  override var fittingSize: NSSize {
    let tw = textWidth(width)
    let th = TwinPermissionGuideContent.height(label, width: tw)
    let h = max(th, TwinNudgingArrow.size.height, dots?.fittingSize.height ?? 0) + 24
    return NSSize(width: width ?? ceil(28 + tw + trailing), height: ceil(h))
  }

  override var intrinsicContentSize: NSSize { fittingSize }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    TwinShapes.fill(fill, bounds, radius: 16)
    fill.backgroundColor = NSColor.windowBackgroundColor.cgColor(in: appearance)
    edge.frame = bounds
    edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 15.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    let tw = textWidth(width)
    let th = TwinPermissionGuideContent.height(label, width: tw)
    let mid = bounds.height / 2
    label.frame = CGRect(x: 14 - 2, y: mid - th / 2, width: tw + 4, height: th)
    var right = bounds.width - 14
    let a = TwinNudgingArrow.size
    arrow?.frame = CGRect(x: right - a.width, y: mid - a.height / 2, width: a.width, height: a.height)
    right -= a.width + 9
    if let dots {
      let ds = dots.fittingSize
      dots.frame = CGRect(x: right - ds.width, y: mid - ds.height / 2, width: ds.width, height: ds.height)
    }
  }
}

