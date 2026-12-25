
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The setup after sign-in, in the card (`SetupView`): page by page with the pointer, what each
/// page sets, and the window going back to the browser's frame at the end. The import is the app's own (`ImportSystem`)
/// reading `SetupFixtureHome` (Arc and Chrome) with a scripted Keychain, so no browser on the Mac is read; the Dock and
/// the default browser are never touched.
extension DewAccountSuites {
  /// `browser` picked on the browsers page (by its row) and counted.
  @MainActor
  static func pick(_ browser: ImportBrowser, _ setup: OnboardingSystem, in w: NSWindow, _ ctx: E2EContext) async throws {
    try await ctx.waitUntil("the browsers found", timeout: 5) { !setup.sources.isEmpty }
    if setup.selectedBrowser != browser {
      if setup.sources.firstIndex(where: { $0.browser == browser }).map({ $0 >= 3 }) == true, setup.sources.count > 4 {
        try await click("setup.moreSources", "More browsers", in: w, ctx)
      }
      try await click("setup.source.\(browser.rawValue)", "\(browser.displayName)'s row", in: w, ctx)
    }
    try await ctx.waitUntil("\(browser.displayName) picked and counted", timeout: 10) {
      setup.selectedBrowser == browser && setup.importFlow?.scanning == false && setup.importFlow?.scan != nil
    }
  }

  @MainActor
  /// Runs `body` with Classic sidebar off (the workspace row and the Locked section, as a new account's app has them),
  /// then puts it back. Automated runs start that way too; a test that turned it on before gets it off here.
  static func withWorkspaceRow(_ app: AppState, in w: NSWindow, _ ctx: E2EContext, _ body: () async throws -> Void) async throws {
    let was = app.preferences.classicSidebar
    app.setBoolPreference(.classicSidebar, false)
    defer { app.setBoolPreference(.classicSidebar, was) }
    try await UISuites().windowAtRest(ctx, "the workspace row drawn", in: w)
    try await body()
  }

  /// Signed in to a new account, setup started fresh and on Pick your look with Personal picked: the theme picker in the
  /// column, the default theme in it. Everything put back after the test.
  @MainActor
  static func openPersonalLook(_ ctx: E2EContext, email: String) async throws -> (AppState, NSWindow, OnboardingSystem) {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    try await E2EDew.signIn(ctx, email: email, name: "Press Tester", newAccount: true)
    let restore = SetupRestore(app: app)
    let theme = app.preferences.customTheme
    ctx.onCleanup {
      app.onboarding = nil
      app.customTheme = theme
      await restore.restore()
      backend.account.logOut()
      await Self.waitForWindowToSettle(w, ctx)
    }
    let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
    setup.allowsDockChange = false
    app.onboarding = setup
    _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
    try await Self.waitForSetupCard(w, app, ctx)
    try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
    _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
    setup.model.go(to: .look)
    _ = try await ctx.visibleControl("setup.page.look", in: w, "Pick your look")
    app.customTheme = .default
    try await Self.click("setup.look.custom", "Personal", in: w, ctx)
    try await ctx.waitUntil("Personal applies", timeout: 2) { app.preferences.colorScheme == .custom }
    _ = try await ctx.visibleControl("setup.page.look.custom", in: w, "Look's theme picker")
    _ = try await ctx.visibleControl("setup.look.picker", in: w, "the theme picker")
    // The column has slid in.
    try await UISuites().windowAtRest(ctx, "the theme picker's column in", in: w)
    return (app, w, setup)
  }

  /// Where a drag on the theme picker's `id` starts: the middle, or the grain dial's top edge (it turns around its middle,
  /// where a press reads no angle).
  static func dragStart(_ id: String, _ control: NSRect) -> NSPoint {
    NSPoint(x: control.midX, y: id == "themePicker.grain" ? control.maxY - 3 : control.midY)
  }

  /// The window and 60 pt around it (window coordinates): a video of it shows the window move, or stay.
  @MainActor
  static func aroundWindow(_ w: NSWindow) -> NSRect {
    NSRect(x: -60, y: -60, width: w.frame.width + 120, height: w.frame.height + 120)
  }

  /// The setup's dots in this build: every page (Pick your apps only when `apps`) less those it leaves out
  /// (`OnboardingModel.leftOut`: the AI, plans and agents pages in a build without them, the plans page unless Dew
  /// Agent is the pick, Sync without Dew's server).
  @MainActor
  static func dots(_ setup: OnboardingSystem, apps: Bool) -> Int {
    (apps ? 12 : 11) - setup.model.leftOut().count
  }

  /// `page`'s dot in this build: `full`, its dot with every page on the path, less the pages left out before it.
  @MainActor
  static func dot(_ setup: OnboardingSystem, _ page: OnboardingPage, full: Int) -> Int {
    let before = OnboardingPage.allCases.prefix { $0 != page }
    return full - setup.model.leftOut().filter { before.contains($0) }.count
  }

  static func click(_ id: String, _ what: String, in w: NSWindow, _ ctx: E2EContext) async throws {
    let frame = try await ctx.visibleControl(id, in: w, what)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
  }

  func addSetupTests(_ s: E2ESuite) {
    let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

    s.test("setup: Later on each optional page sets its defaults and still offers the default browser", requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-later@example.com", name: "Setup Tester")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.commandSystem?.env.modals.dismiss()
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.setUpWithDew = false
      app.onboarding = setup
      try await Self.waitForSetupCard(w, app, ctx)
      setup.model.go(to: .look)
      setup.defaultBrowserForSnapshots = URL(fileURLWithPath: "/Applications/Safari.app")
      let originalIcon = setup.appIcon
      ctx.onCleanup { AppIconController.shared.select(originalIcon) }
      let originalSync = backend.sync?.autoSync
      for page in [OnboardingPage.look, .appIcon, .browsing, .sync] {
        _ = try await ctx.visibleControl("setup.page.\(page.rawValue)", in: w, "Optional step")
        if page == .look || page == .appIcon {
          setup.colorScheme = .dark
          setup.appIcon = .luna
        }
        if page != .sync {
          setup.setAdBlocker(on: false)
          setup.setShortcutMode(.modern)
        }
        try await Self.click("setup.later", "Defer the rest", in: w, ctx)
        _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Still offer the default choice")
        ctx.expect(!setup.model.completed && !setup.askingForDefault, "Wait for the person to choose")
        ctx.expect(backend.sync?.autoSync == originalSync, "Later leaves sync alone")
        if page == .look { ctx.expect(setup.colorScheme == .system, "Use the Mac’s appearance") }
        if page == .appIcon { ctx.expect(setup.colorScheme == .dark, "Keep the completed appearance choice") }
        if page == .look || page == .appIcon { ctx.expect(setup.appIcon == .dew, "Use Dew’s icon") }
        if page != .sync {
          ctx.expect(setup.adBlockerOn && setup.settings.shortcutMappingMode == .classic, "Block ads and use Classic")
        }
        try await Self.click("setup.back", "Back to where setup was deferred", in: w, ctx)
        _ = try await ctx.visibleControl("setup.page.\(page.rawValue)", in: w, "Back to the same page")
        if page != .sync { try await Self.click("setup.primary", "Continue", in: w, ctx) }
      }
      try await Self.click("setup.later", "Defer Sync", in: w, ctx)
      try await Self.click("setup.notNow", "Keep the current browser", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.welcome", in: w, "The regular welcome card follows")
    }

    // The agents page's own tests, in a build that has it.
    s.addTests(at: "setup.agents")

    s.test("setup: the Arc path in the card, five steps; the import lands, each page's choice applies, Let's go back to the browser frame",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
      try await E2EDew.signIn(ctx, email: "setup-arc@example.com", name: "Setup Tester")
      let restore = SetupRestore(app: app)
      // As on a Mac whose Passwords helper accepts Dew: Your passwords has Apple Passwords' Connect under AutoFill.
      let savedOffered = PasswordsSystem.applePasswordsOffered
      PasswordsSystem.applePasswordsOffered = { true }
      ctx.onCleanup { PasswordsSystem.applePasswordsOffered = savedOffered }
      // A new profile's keyboard (`SetupRestore` puts the run's back): Browse in peace starts it on Classic. As a dev
      // copy starts it: Search from anywhere off, still untouched (`startSearchFromAnyApp`).
      var newKeyboard = CommandSettings()
      newKeyboard.searchFromAnyApp = false
      app.commandSystem?.env.settings.restore(newKeyboard)
      let favoritesBefore = app.library.favorites(for: app.currentWorkspace).count
      let frame = w.frame
      let dock = RecordingDock()
      let keychain = E2EScriptedKeychain(answers: [FixtureChromeHome.safeStoragePassword])
      // As a new account sees it (design rule P2): Classic sidebar off, so the preview has the workspace
      // row and the Locked section, in every capture of the walk.
      let safeBefore = app.preferences.classicSidebar
      app.setBoolPreference(.classicSidebar, false)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        app.setBoolPreference(.classicSidebar, safeBefore)
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: dock, keychain: keychain, ctx)
      SetupFlowAgents.fixAgents?(setup)
      var finished = 0
      let finish = setup.onFinished
      setup.onFinished = { finished += 1; finish() }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup

      // The browsers: the window is the card, Arc (the default) picked, five steps.
      try await ctx.waitUntil("the window is the 940 × 560 card", timeout: 4) {
        controller.showsSignInCard && w.contentView?.bounds.size == Metrics.signInWindowSize
      }
      ctx.expect(!w.styleMask.contains(.resizable), "the setup card isn't resizable")
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.pick(.arc, setup, in: w, ctx)
      let arcRow = try ctx.unwrap(setup.sources.first { $0.browser == .arc }, "Arc among the browsers")
      ctx.expect(arcRow.hasData && arcRow.summary?.contains("3 spaces") == true, "Arc's summary counted", arcRow.summary ?? "nil")
      ctx.expectEqual(setup.model.stepCount, Self.dots(setup, apps: false), "Arc brings its favorites as applets: no Pick your apps")
      ctx.expect(E2EViewFrames.frame("setup.back", in: w) == nil, "no chevron on the first step")
      ctx.capture(w, "setup-import-pick")
      let continueFrame = try await ctx.visibleControl("setup.primary", in: w, "Continue with Arc")
      await E2EInput.click(at: NSPoint(x: continueFrame.midX, y: continueFrame.midY), in: w)

      // What comes over: Arc's rows, all ticked (extensions too), the main action in the same place.
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "what comes over")
      let flow = try ctx.unwrap(setup.importFlow, "the import's flow")
      _ = try await ctx.visibleControl("setup.importItem.spaces", in: w, "Spaces → Workspaces")
      ctx.expectEqual(setup.importRows.first { $0.id == "spaces" }?.count, "3", "Arc's three spaces counted")
      ctx.expect(flow.selectedTypes.contains(.extensions) && flow.selectedTypes.contains(.session), "the sidebar ticked, extensions too")
      ctx.expectEqual(flow.upcomingPrompts.first, .keychain, "macOS will still ask for Keychain access")
      ctx.expect(E2EViewFrames.frame("setup.importHeadsUp", in: w) == nil, "no extra password prompt on the choices page")
      // The step slides in from 12 pt to the right while the last one fades: measure once it's the only one, at rest.
      try await ctx.waitUntil("the step's slide ended", timeout: 3) {
        let frames = E2EViewFrames.frames("setup.primary", in: w)
        return frames.count == 1 && abs(frames[0].minX - continueFrame.minX) < 0.5
      }
      let bring = try await ctx.visibleControl("setup.primary", in: w, "Bring it over")
      ctx.expect(abs(bring.midY - continueFrame.midY) < 1, "the main action keeps its place from step to step",
                 "Continue at y \(continueFrame.midY), Bring it over at y \(bring.midY)")
      ctx.expect(!setup.previewSpec.highlights.isEmpty && !setup.previewSpec.landed, "the preview tags where each row lands")
      ctx.capture(w, "setup-import-what")
      await E2EInput.click(at: NSPoint(x: bring.midX, y: bring.midY), in: w)
      try await ctx.waitUntil("all moved in", timeout: 30) { setup.model.importStage == .done && flow.stage != .importing }
      let summary = try ctx.unwrap(flow.summary, "what came in")
      ctx.expectEqual(summary.workspaces, 3, "Arc's spaces became workspaces")
      ctx.expectEqual(summary.passwords, 1, "the login came in")
      ctx.expectEqual(keychain.asked, 1, "the Keychain asked once")
      ctx.expect(flow.problem == nil, "nothing left out", flow.problem?.message ?? "")
      _ = try await ctx.visibleControl("setup.transfer", in: w, "The transfer shows its result")
      let favorites = summary.favorites
      // Pick your apps comes only when no favorites came over and the profile has none (a real profile may be full).
      let showsApps = favorites == 0 && favoritesBefore == 0
      ctx.expectEqual(setup.model.stepCount, Self.dots(setup, apps: showsApps), "Pick your apps comes only when no applets came over")
      ctx.expect(setup.previewSpec.landed && !setup.previewSpec.highlights.isEmpty && setup.previewSpec.page == .newPage,
                 "the preview shows the user's library, its tags green")
      ctx.expect(!setup.model.canGoBack, "no way back from a finished import")
      // Its extension installs behind the page, which counts it in.
      let installer = try ctx.unwrap(flow.installer, "its extensions installing")
      try await ctx.waitUntil("its extension added", timeout: 10) { installer.isFinished }
      ctx.expectEqual(setup.importRows.first { $0.id == "extensions" }?.count, "1", "the Extensions row counts it")
      try await UISuites().windowAtRest(ctx, "the page shows the count", in: w)
      ctx.expect(!(app.commandSystem?.env.context.tabs ?? []).contains { $0.url?.host == "chromewebstore.google.com" },
                 "no store page behind the setup")
      // The page before fades out with its chevron.
      try await ctx.waitUntil("the chevron goes once it's done", timeout: 3) { E2EViewFrames.frame("setup.back", in: w) == nil }
      // Arc's extensions from folders: recorded for their page, nothing loaded, no group on the page (it opens after).
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let recordBefore = extensions.unpackedRecord
      ctx.onCleanup {
        extensions.unpackedRecord = recordBefore
        extensions.unpackedStore.save(recordBefore)
        extensions.unpackedOffer = nil
        for tab in app.commandSystem?.env.context.tabs ?? [] where DewPage.page(tab.url) == .unpackedExtensions {
          app.commandSystem?.env.context.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        }
      }
      let folderNames = Set(extensions.unpackedRecord.entries.map(\.name))
      ctx.expect(folderNames.isSuperset(of: ["Fixture Dev Tool", "Fixture Page Ruler"]), "Arc's two from folders recorded", "\(folderNames)")
      ctx.expect(extensions.unpackedRecord.entries.allSatisfy { extensions.model.info($0.id) == nil }, "none loaded")
      ctx.expect(flow.folderCount == 2, "counted for their page", "\(flow.folderCount)")
      ctx.capture(w, "setup-import-done")
      // A new account's sidebar (Classic sidebar off): the preview has the workspace row, its tags in reach.
      try await Self.withWorkspaceRow(app, in: w, ctx) {
        ctx.expect(setup.previewSpec.workspaceRow, "the preview draws the workspace row")
        ctx.capture(w, "setup-import-done-row")
      }
      try await ctx.waitUntil("clean import moves on without confirmation", timeout: 5) { setup.model.page != .importData }
      if setup.model.page == .apps { try await Self.click("setup.primary", "Not now", in: w, ctx) }
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      ctx.expectEqual(env.settings.settings.preferredSearchEngine, .duckDuckGo, "search follows the imported profile")

      let leftOut = setup.model.leftOut()
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "Choose a password manager")
      ctx.expectEqual(setup.model.step, Self.dot(setup, .passwords, full: showsApps ? 3 : 2), "Passwords before agents")
      try await SetupFlowAgents.passwords?(setup, w, ctx)
      // The password managers: in Dew's glass, its own window beside the card (`dewPopover`). 1Password's Mac app on
      // this Mac (a fake lookup): "On this Mac" under it, the rest as before, Dew Keychain first.
      let savedLocator = extensions.appLocator
      extensions.appLocator = { $0 == "com.1password.1password" ? URL(fileURLWithPath: "/Applications/1Password.app") : nil }
      ctx.onCleanup { extensions.appLocator = savedLocator }
      ctx.expect(E2EViewFrames.frame("setup.basics.applePasswords", in: w) != nil, "Apple Passwords' Connect under AutoFill")
      @MainActor func row(_ id: String, in view: NSView?) -> SetupSettingRow? {
        guard let view else { return nil }
        if let row = view as? SetupSettingRow, row.focusKey == id { return row }
        return view.subviews.lazy.compactMap { row(id, in: $0) }.first
      }
      let appleRow = try ctx.unwrap(row("setup.basics.applePasswords", in: w.contentView), "Apple Passwords' row")
      ctx.expect(appleRow.shownValue == "Connect", "its value shows: Connect", appleRow.shownValue ?? "none")
      ctx.capture(w, "setup-apple-passwords-row")
      try await Self.click("setup.basics.passwords", "Passwords", in: w, ctx)
      try await ctx.waitUntil("the password managers open in Dew's glass", timeout: 3) { windowShowing("setup.passwordsMenu") != nil }
      if let (menu, _) = windowShowing("setup.passwordsMenu") { try await UISuites().windowAtRest(ctx, "the password managers shown", in: menu) }
      ctx.capture(w, "setup-browsing-passwords")
      if let (mw, _) = windowShowing("setup.passwordsMenu") {
        _ = ctx.capture(mw, "setup-browsing-passwords-menu")
        // Its rows in both appearances ("On this Mac" under 1Password).
        let scheme = app.preferences.colorScheme
        for look in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = look
          // The menu keeps the setup window's appearance; only its fill follows the app's look.
          try await UISuites().windowAtRest(ctx, "the menu's rows in \(look.rawValue)", in: mw)
          _ = ctx.capture(mw, "setup-browsing-passwords-menu-\(look.rawValue)")
        }
        app.colorScheme = scheme
        try await UISuites().windowAtRest(ctx, "the look back", in: w)
      }
      let (rw, row) = try ctx.unwrap(windowShowing("setup.passwordsMenu.\(ExtensionDefaults.off)"), "\"No password manager\" is a choice")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: rw)
      try await ctx.waitUntil("the menu goes, then the pick applies", timeout: 3) {
        windowShowing("setup.passwordsMenu") == nil && extensions.currentPasswordManager == ExtensionDefaults.off
      }
      extensions.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      // One not installed (Bitwarden): it installs quietly behind the setup, no store page; Dew Keychain until it's in,
      // and the row reads as before. The store here is slow and then unreachable: the pick stays for the next launch.
      let bitwarden = ExtensionDefaults.passwordManagers[4].id
      if extensions.model.info(bitwarden) == nil {
        let tabsBefore = env.context.tabs.count
        extensions.installsDefaultExtensions = true
        extensions.defaultsStore = SetupSlowStore()
        ctx.onCleanup {
          extensions.installsDefaultExtensions = false
          extensions.defaultsStore = nil
          extensions.model.cancelExpectedInstall(bitwarden)
        }
        try await Self.click("setup.basics.passwords", "Passwords", in: w, ctx)
        try await ctx.waitUntil("the password managers again", timeout: 3) { windowShowing("setup.passwordsMenu.\(bitwarden)") != nil }
        let (bw, bitwardenRow) = try ctx.unwrap(windowShowing("setup.passwordsMenu.\(bitwarden)"), "Bitwarden is a choice")
        await E2EInput.click(at: NSPoint(x: bitwardenRow.midX, y: bitwardenRow.midY), in: bw)
        try await ctx.waitUntil("installing in the background", timeout: 3) {
          extensions.defaultInstall(.passwordManager) == DefaultExtensionInstall(name: "Bitwarden", isInstalling: true)
        }
        for look in [ColorSchemeSetting.light, .dark] {
          setup.colorScheme = look
          try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
          ctx.capture(w, "setup-passwords-bitwarden-\(look.rawValue)")
        }
        setup.colorScheme = .light
        ctx.expect(env.context.webStoreTabID(for: bitwarden) == nil && env.context.tabs.count == tabsBefore, "no store page behind the setup")
        ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain until it's in")
        ctx.expectEqual(extensions.shownDefault(.passwordManager), bitwarden, "the row shows the pick meanwhile")
        try await ctx.waitUntil("the store unreachable: not installed yet", timeout: 10) {
          extensions.defaultInstall(.passwordManager) == DefaultExtensionInstall(name: "Bitwarden", isInstalling: false, hasFailed: true)
        }
        ctx.expectEqual(extensions.model.pendingDefaults[.passwordManager], bitwarden, "the pick stays for the next launch's try")
        extensions.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        // On for Bitwarden only: off before Continue, so leaving Browse in peace with the ad blocker on doesn't begin
        // uBlock Origin Lite's install from this store, an installer the tests after this one in the launch would find.
        extensions.installsDefaultExtensions = false
        extensions.defaultsStore = nil
      }
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // Your AI, then the plans and agents pages, in a build that has them (`OnboardingModel.leftOut`): their checks
      // are the build's own.
      if !leftOut.contains(.ai), let agentsPage = SetupFlowAgents.agentsPage {
        _ = try await ctx.visibleControl("setup.page.ai", in: w, "Your AI")
        ctx.expectEqual(setup.model.step, Self.dot(setup, .ai, full: showsApps ? 4 : 3), "Your AI after Passwords")
        try await agentsPage(setup, w, ctx)
      }

      // Look: three choices (Light and Dark are the picker's); System applies at once.
      _ = try await ctx.visibleControl("setup.page.look", in: w, "Look")
      _ = try await ctx.visibleControl("setup.later", in: w, "Can defer from here on")
      ctx.expect(E2EViewFrames.frame("setup.look.light", in: w) == nil && E2EViewFrames.frame("setup.look.dark", in: w) == nil,
                 "no Light or Dark tile")
      try await Self.click("setup.look.system", "System", in: w, ctx)
      try await ctx.waitUntil("System applies", timeout: 2) { app.preferences.colorScheme == .system }
      try await UISuites().windowAtRest(ctx, "System applied", in: w)
      ctx.capture(w, "setup-look")
      // Personal: its tile picks Custom and puts the theme picker in the column; Back returns to the tiles.
      let oldTheme = app.preferences.customTheme
      app.customTheme = .default
      try await Self.click("setup.look.custom", "Personal", in: w, ctx)
      try await ctx.waitUntil("Personal applies", timeout: 2) { app.preferences.colorScheme == .custom }
      _ = try await ctx.visibleControl("setup.page.look.custom", in: w, "Look's theme picker")
      _ = try await ctx.visibleControl("setup.look.picker", in: w, "the theme picker")
      // The columns cross-fade: the capture waits for it.
      try await UISuites().windowAtRest(ctx, "the columns cross-faded", in: w)
      ctx.capture(w, "setup-look-custom")
      setup.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
      try await ctx.waitUntil("the picker's colors are the theme's", timeout: 2) {
        app.preferences.customTheme.uses(CustomTheme.gradientPresets[4])
      }
      try await UISuites().windowAtRest(ctx, "the gradient applied", in: w)
      ctx.capture(w, "setup-look-custom-gradient")
      setup.customTheme.appearance = .dark
      try await UISuites().windowAtRest(ctx, "the gradient in dark", in: w)
      ctx.capture(w, "setup-look-custom-gradient-dark")
      setup.customTheme.appearance = .auto
      try await Self.click("setup.later", "Defer from Personal", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "From Personal to default browser")
      try await Self.click("setup.back", "Back to Personal", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.look.custom", in: w, "The same theme picker")
      try await Self.click("setup.back", "See the other looks", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.look", in: w, "Look's tiles again")
      ctx.expectEqual(app.preferences.colorScheme, .custom, "Personal stays picked")
      try await UISuites().windowAtRest(ctx, "Look's tiles back", in: w)
      ctx.capture(w, "setup-look-custom-picked")
      app.customTheme = oldTheme
      try await Self.click("setup.look.magic", "Magic", in: w, ctx)
      try await ctx.waitUntil("Magic applies", timeout: 2) { app.preferences.colorScheme == .magic }
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // Pick your icon: a pick is on the Dock at once (and in the preview's Dock); Dew's own put back after.
      _ = try await ctx.visibleControl("setup.page.appIcon", in: w, "Pick your icon")
      let icons = AppIconController.shared
      let iconBefore = icons.choice
      ctx.onCleanup { icons.select(iconBefore) }
      _ = try await ctx.visibleControl("setup.preview.dockIcon", in: w, "the preview's Dock")
      try await Self.click("setup.appIcon.luna", "Luna", in: w, ctx)
      try await ctx.waitUntil("Luna is the pick", timeout: 2) { icons.choice == .luna }
      for look in [ColorSchemeSetting.light, .dark] {
        setup.colorScheme = look
        try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
        ctx.capture(w, "setup-appicon-\(look.rawValue)")
      }
      setup.colorScheme = .light
      try await Self.click("setup.appIcon.dew", "Dew", in: w, ctx)
      try await ctx.waitUntil("Dew's own again", timeout: 2) { icons.choice == .dew }
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // Browse in peace: the ad blocker starts off and the spam ad stays, so there's time to try it; on pops it, off
      // brings it back, on pops it again. The password managers open in Dew's glass,
      // not AppKit's menu; Classic is a card.
      _ = try await ctx.visibleControl("setup.page.browsing", in: w, "Browse in peace")
      ctx.expectEqual(setup.model.step, Self.dot(setup, .browsing, full: showsApps ? 9 : 8), "No standalone search step")
      try await ctx.waitUntil("the blocker starts off", timeout: 2) { !setup.adBlockerOn }
      ctx.expect(setup.previewSpec.page == .adDemo && !setup.previewSpec.adBlocked && extensions.currentAdBlocker == ExtensionDefaults.off,
                 "the ad page, with the blocker off")
      _ = await ctx.poll(timeout: 1.5) { E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil }
      ctx.expect(E2EViewFrames.frame("setup.adDemo.ad", in: w) != nil, "the ad stays until they turn the blocker on")
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("on: the ad pops", timeout: 4) { E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil }
      ctx.expect(setup.adBlockerOn, "on is saved")
      let blockerBefore = extensions.currentAdBlocker
      // Settled: the bits gone, the text closed up, the note showing.
      try await UISuites().windowAtRest(ctx, "the ad's bits gone", in: w)
      ctx.capture(w, "setup-browsing-clean")
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("off: the ad comes back", timeout: 2) { E2EViewFrames.frame("setup.adDemo.ad", in: w) != nil }
      ctx.expect(!setup.adBlockerOn && extensions.currentAdBlocker == ExtensionDefaults.off, "off is saved")
      try await UISuites().windowAtRest(ctx, "the ad back", in: w)
      ctx.capture(w, "setup-browsing-ad")
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      // Mid-burst: most of the way blown up.
      await ctx.sleep(Motion.duration(PreviewAdPage.inflate * 0.8))
      ctx.capture(w, "setup-browsing-burst")
      try await ctx.waitUntil("on: popped again", timeout: 3) { E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil }
      ctx.expectEqual(extensions.currentAdBlocker, blockerBefore, "on again: the same blocker as before, not another")
      // With Reduce Motion: no burst, the ad fades.
      Motion.reduceMotionOverride = true
      ctx.onCleanup { Motion.reduceMotionOverride = nil }
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("off: back", timeout: 2) { E2EViewFrames.frame("setup.adDemo.ad", in: w) != nil }
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("on, Reduce Motion: it fades away", timeout: 2) { E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil }
      try await UISuites().windowAtRest(ctx, "the ad faded", in: w)
      ctx.capture(w, "setup-browsing-reduced-motion")
      Motion.reduceMotionOverride = nil
      ctx.expectEqual(extensions.currentAdBlocker, blockerBefore, "and the same blocker again")
      // DEW_SETUP_AD_CLIP=1: the balloon and its pop as frames for a clip, played 5 × slower so each is caught; each
      // frame's name has its time in the animation at the app's speed (ms), so the clip plays it at real speed.
      if ProcessInfo.processInfo.environment["DEW_SETUP_AD_CLIP"] != nil {
        try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
        try await ctx.waitUntil("off: back", timeout: 2) { E2EViewFrames.frame("setup.adDemo.ad", in: w) != nil }
        try await UISuites().windowAtRest(ctx, "the ad back", in: w)
        let saved = Motion.factor
        let slow = 5.0
        Motion.factor = saved * slow
        ctx.onCleanup { Motion.factor = saved }
        let preview = try ctx.unwrap(E2EViewFrames.frame("setup.preview", in: w), "the preview")
        var frames: [(ms: Int, image: CGImage)] = []
        let start = Date()
        try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
        while Date().timeIntervalSince(start) < 2.6 * slow * saved {
          if let image = WindowServerCapture.windowImage(w) { frames.append((Int(Date().timeIntervalSince(start) / slow * 1000), image)) }
          await ctx.sleep(0.02)  // a frame each 20 ms of the clip
        }
        Motion.factor = saved
        // Only the preview (the page's ad), in the window's pixels.
        let bounds = w.contentView?.bounds.size ?? w.frame.size
        let scale = CGFloat(frames.first?.image.width ?? 1) / bounds.width
        let crop = CGRect(x: preview.minX * scale, y: (bounds.height - preview.maxY) * scale,
                          width: preview.width * scale, height: preview.height * scale)
        for (index, frame) in frames.enumerated() {
          if let cut = frame.image.cropping(to: crop), let png = WindowServerCapture.pngData(cut) {
            ctx.attach(png, name: String(format: "setup-adclip-%03d-%05d.png", index, frame.ms), allowedWhenPrivate: true)
          }
        }
        ctx.log("ad clip: \(frames.count) frames over \(frames.last?.ms ?? 0) ms")
      }
      // Shortcuts: Classic first and picked, for a new profile; Modern then Classic again apply.
      ctx.expectEqual(env.settings.settings.shortcutMappingMode, .classic, "a new profile starts on Classic")
      let classicCard = try ctx.unwrap(E2EViewFrames.frame("setup.shortcuts.classic", in: w), "the Classic card")
      let modernCard = try ctx.unwrap(E2EViewFrames.frame("setup.shortcuts.modern", in: w), "the Modern card")
      ctx.expect(classicCard.minX < modernCard.minX, "Classic before Modern", "\(classicCard) \(modernCard)")
      try await Self.click("setup.shortcuts.modern", "Modern", in: w, ctx)
      ctx.expectEqual(env.settings.settings.shortcutMappingMode, .modern, "shortcut mode: Modern")
      try await Self.click("setup.shortcuts.classic", "Classic", in: w, ctx)
      ctx.expectEqual(env.settings.settings.shortcutMappingMode, .classic, "shortcut mode")
      for look in [ColorSchemeSetting.light, .dark] {
        setup.colorScheme = look
        try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
        ctx.capture(w, "setup-browsing-\(look.rawValue)")
      }
      setup.colorScheme = .light
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // Sync, after Browse in peace: what syncs and its switch, two Macs syncing on
      // the right. On by default when signed in, but only a choice until Continue: nothing turns on while the person decides.
      _ = try await ctx.visibleControl("setup.page.sync", in: w, "Sync")
      ctx.expectEqual(setup.model.step, Self.dot(setup, .sync, full: showsApps ? 10 : 9), "Sync: after Browse in peace")
      _ = try await ctx.visibleControl("setup.syncPicture", in: w, "two Macs syncing on the right")
      let syncBefore = backend.sync?.autoSync ?? []
      ctx.expect(setup.syncOn, "the switch starts on")
      for look in [ColorSchemeSetting.light, .dark] {
        setup.colorScheme = look
        try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
        ctx.capture(w, "setup-sync-on-\(look.rawValue)")
      }
      setup.colorScheme = .light
      try await Self.click("setup.sync.toggle", "Sync's switch", in: w, ctx)
      try await ctx.waitUntil("Sync's switch turns off", timeout: 2) { !setup.syncOn }
      ctx.expectEqual(backend.sync?.autoSync ?? [], syncBefore, "off on the page: auto-sync untouched until Continue")
      for look in [ColorSchemeSetting.light, .dark] {
        setup.colorScheme = look
        try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
        ctx.capture(w, "setup-sync-off-\(look.rawValue)")
      }
      setup.colorScheme = .light
      try await Self.click("setup.sync.toggle", "Sync's switch", in: w, ctx)
      try await ctx.waitUntil("Sync's switch turns back on", timeout: 2) { setup.syncOn }
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Default browser, after Sync")
      if let sync = backend.sync {
        ctx.expect(sync.autoSync.contains(.session), "Continue with the switch on: auto-sync's Workspaces & Pages on")
        // The rest of the walk as before (no live sync running behind it).
        sync.setAutoSync(syncBefore, showNotification: false)
      }

      // Default browser: never changed in a test; Not now moves on.
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Default browser")
      ctx.expectEqual(setup.model.step, Self.dot(setup, .defaultBrowser, full: showsApps ? 11 : 10),
                      "Default browser's step: after Passwords, Agents, Look, Pick your icon, Browsing and Sync")
      // Share usage stats: the tick is Settings' switch; See what's shared opens What Dew shares in the column, its switch
      // the same setting, Done (or the chevron) back to the step.
      let sharedBefore = app.preferences.shareUsageStats
      ctx.onCleanup { app.setBoolPreference(.shareUsageStats, sharedBefore) }
      app.setBoolPreference(.shareUsageStats, true)
      try await Self.click("setup.usageStats", "Share usage stats", in: w, ctx)
      try await ctx.waitUntil("the tick turns it off", timeout: 2) { !app.preferences.shareUsageStats }
      try await Self.click("setup.usageStats.see", "See what's shared", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser.usageStats", in: w, "What Dew shares")
      _ = try await ctx.visibleControl("setup.usageStats.list", in: w, "what's sent")
      ctx.expectEqual(setup.model.page, .defaultBrowser, "What Dew shares is inside the step")
      try await UISuites().windowAtRest(ctx, "What Dew shares shown", in: w)
      ctx.capture(w, "setup-usage-stats-off")
      try await Self.click("setup.usageStats.switch", "Share usage stats' switch", in: w, ctx)
      try await ctx.waitUntil("the switch turns it back on", timeout: 2) { app.preferences.shareUsageStats }
      try await UISuites().windowAtRest(ctx, "the switch on", in: w)
      ctx.capture(w, "setup-usage-stats")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "the chevron goes back to the step")
      try await Self.click("setup.usageStats.see", "See what's shared", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser.usageStats", in: w, "What Dew shares again")
      try await Self.click("setup.usageStats.done", "Done", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Done goes back to the step")
      ctx.expect(app.preferences.shareUsageStats, "still on")
      if setup.dewIsDefault {
        try await Self.click("setup.primary", "Continue", in: w, ctx)
      } else {
        ctx.expect(E2EViewFrames.frame("setup.currentDefault", in: w) != nil, "the current default browser is named")
        try await UISuites().windowAtRest(ctx, "Make it the default shown", in: w)
        ctx.capture(w, "setup-default-browser")
        try await Self.click("setup.notNow", "Not now", in: w, ctx)
      }

      // Welcome: the account's name, Keep in Dock (ticked), Let's go.
      _ = try await ctx.visibleControl("setup.page.welcome", in: w, "Welcome")
      ctx.expectEqual(setup.firstName, "Setup", "the card greets the account's first name")
      _ = try await ctx.visibleControl("setup.memberName", in: w, "the member card's name")
      _ = try await ctx.visibleControl("setup.keepInDock", in: w, "Keep Dew in the Dock")
      ctx.expect(setup.keepInDock, "Keep in Dock is ticked")
      try await UISuites().windowAtRest(ctx, "Welcome shown", in: w)
      ctx.capture(w, "setup-welcome")
      // Through the growth to the browser, small-window mode stays as the browser's frame has it: the card's width on the
      // first steps (under the threshold) hid the sidebar and showed it again mid-growth.
      var smallOnTheWay = false
      let growth = E2EFrameTimer()
      growth.onTick = { _ in if app.layout.isSmallWindow { smallOnTheWay = true } }
      if let content = w.contentView { growth.start(on: content) }
      try await Self.click("setup.primary", "Let's go", in: w, ctx)
      try await ctx.waitUntil("set up: the card gives way to the browser at its frame", timeout: 5) {
        app.onboarding == nil && !controller.showsSignInCard && w.frame == frame && w.styleMask.contains(.resizable)
      }
      growth.stop()
      if frame.width >= LayoutState.smallWindowWidthThreshold {
        ctx.expect(!smallOnTheWay, "the sidebar stays through the growth (no small-window mode from a frame on the way)")
      }
      ctx.expectEqual(finished, 1, "setup finishes once")
      ctx.expect(setup.store.load().completed, "setup is remembered as done")
      ctx.expectEqual(dock.added, [Bundle.main.bundleURL], "Dew was added to the Dock once")
      // Then the page of Arc's extensions from folders, once.
      try await ctx.waitUntil("their page in front", timeout: 5) { app.currentWorkspace?.primaryTab?.dewPage == .unpackedExtensions }
      ctx.expect(extensions.unpackedRecord.openedAfterSetup, "remembered as opened")
      _ = try await ctx.visibleControl("unpacked.list", in: w, "the page's rows", timeout: 5)
      try await UISuites().windowAtRest(ctx, "the page's rows shown", in: w)
      ctx.capture(w, "setup-unpacked-page")
      extensions.openUnpackedExtensionsPageAfterSetup()
      ctx.expectEqual((app.commandSystem?.env.context.tabs ?? []).filter { DewPage.page($0.url) == .unpackedExtensions }.count, 1,
                      "only once")
    }

    s.test("setup: Start fresh shows Pick your apps (eight steps); picks become applets, going back and unpicking takes one off",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      // A new account (the server makes it now), as a new user's setup has.
      try await E2EDew.signIn(ctx, email: "setup-fresh@example.com", name: "Fresh Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      ctx.expect(SignInModalView.postsSignedInToast(account: backend.account, app: app), "no setup to follow: the toast says signed in")
      app.onboarding = setup
      ctx.expect(!SignInModalView.postsSignedInToast(account: backend.account, app: app),
                 "a new account with setup following in the card: no \"Signed in to Dew\" toast over it")
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      ctx.expectEqual(setup.model.stepCount, Self.dots(setup, apps: true), "no import: Pick your apps is on the path")
      ctx.expectEqual(setup.model.step, 2, "Pick your apps is the second step")
      ctx.expect(setup.importSummary == nil && app.library.workspaces.allSatisfy { workspace in restore.workspaces.contains { $0 === workspace } }, "nothing was imported")
      // The preview zooms in on the favorites as the page comes.
      try await UISuites().windowAtRest(ctx, "the preview zoomed in", in: w)
      ctx.expect(E2EViewFrames.frame("setup.skipApps", in: w) == nil, "Favorites has one action")
      if setup.pickedApps.isEmpty { ctx.expectEqual(setup.favoritesAction, "Not now", "Nothing picked") }
      ctx.capture(w, "setup-apps")
      guard let scope = app.currentWorkspace?.editableFavoriteScope else {
        try ctx.skip("this profile's current workspace is private: nothing to pick")
      }
      // A full set (a real profile's): two places made on the clone for the picks, put back afterwards.
      let set = app.library.favorites(in: scope)
      let freed = setup.favoritePlaces >= 2 ? [] : Array(set.suffix(2 - setup.favoritePlaces).reversed())
      let freedAt = freed.map { tab in set.firstIndex { $0 === tab } ?? set.count }
      for tab in freed { app.library.removeFavorite(tab) }
      ctx.onCleanup {
        // The picks off first (this runs before the restore), then the freed ones back in their places.
        for tab in app.library.favorites(in: scope) where !set.contains(where: { $0 === tab }) { app.library.removeFavorite(tab) }
        for (tab, index) in zip(freed, freedAt).reversed() { app.library.insertFavorite(tab, in: scope, at: index) }
      }
      try ctx.require(setup.favoritePlaces >= 2, "two places for the picks", "\(setup.favoritePlaces)")
      let before = Set(app.library.favorites(for: app.currentWorkspace).map(\.id))
      let active = app.library.activeFavorite
      try await Self.click("setup.app.github", "GitHub", in: w, ctx)
      if setup.pickedApps.count == 1 { ctx.expectEqual(setup.favoritesAction, "Add 1 favorite", "One pick") }
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      ctx.expectEqual(setup.pickedApps, ["github", "linear"], "two picks, in order")
      ctx.expectEqual(Array(setup.previewSpec.favorites.compactMap { $0 }.suffix(2)), [.asset("github"), .asset("linear")],
                      "the picks land in the preview's applets")
      ctx.expectEqual(setup.favoritesAction, "Add 2 favorites", "Use the visible count")
      // The picks on the zoomed preview's tiles, in each look, then Light again.
      for look in [ColorSchemeSetting.light, .dark] {
        setup.colorScheme = look
        try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
        ctx.capture(w, "setup-apps-picked-\(look.rawValue)")
      }
      setup.colorScheme = .light
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      @MainActor func added() -> [String] {
        app.library.favorites(for: app.currentWorkspace).filter { !before.contains($0.id) }.compactMap { $0.url?.host() }
      }
      ctx.expectEqual(Set(added()), ["github.com", "linear.app"], "the picks became applets")
      ctx.expect(app.library.activeFavorite === active, "they weren't opened")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps again")
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(added(), ["github.com"], "unpicking Linear took its applet off; GitHub stays")
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    s.test("setup: an app dragged onto a pinned page slot is picked in that slot; picks move along, refused drops change nothing, and the sidebar follows the slots",
           requires: [.fixtures, .shellDriver]) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-drag@example.com", name: "Drag Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      guard let scope = app.currentWorkspace?.editableFavoriteScope else {
        try ctx.skip("this profile's current workspace is private: nothing to pick")
      }
      // Four places for the picks (a profile with more favorites: some taken off on the clone, put back afterwards).
      let set = app.library.favorites(in: scope)
      let freed = setup.favoritePlaces >= 4 ? [] : Array(set.suffix(4 - setup.favoritePlaces).reversed())
      let freedAt = freed.map { tab in set.firstIndex { $0 === tab } ?? set.count }
      for tab in freed { app.library.removeFavorite(tab) }
      ctx.onCleanup {
        for tab in app.library.favorites(in: scope) where !set.contains(where: { $0 === tab }) { app.library.removeFavorite(tab) }
        for (tab, index) in zip(freed, freedAt).reversed() { app.library.insertFavorite(tab, in: scope, at: index) }
      }
      try ctx.require(setup.favoritePlaces >= 4, "four places for the picks", "\(setup.favoritePlaces)")
      let places = setup.favoritePlaces
      let first = BrowserLibrary.defaultFavoriteLimit - places
      // The preview zooms in on the favorites as the page comes.
      try await ctx.waitUntil("the applets' places on the preview", timeout: 3) { E2EViewFrames.frame("setup.slot.5", in: w) != nil }
      try await UISuites().windowAtRest(ctx, "the preview zoomed in", in: w)
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("setup-apps-drag-video")) : nil
      @MainActor func center(_ id: String, _ what: String) async throws -> NSPoint {
        let frame = try await ctx.visibleControl(id, in: w, what)
        return NSPoint(x: frame.midX, y: frame.midY)
      }
      /// `app`'s tile dragged onto place `slot` (or `to`), held there while `over` checks what the preview shows, let go.
      @MainActor func drag(_ app: String, toSlot slot: Int? = nil, to point: NSPoint? = nil,
                           over: (@MainActor () async throws -> Void)? = nil) async throws {
        let from = try await center("setup.app.\(app)", "\(app)'s tile")
        var to = point ?? .zero
        if point == nil { to = try await center("setup.slot.\(slot ?? 0)", "place \(slot ?? 0)") }
        film?.mark("drag \(app)")
        let gesture = await E2EDragGesture.begin(at: from, in: w)
        await gesture.move(to: to, duration: 0.6)
        await gesture.hover(0.3)
        try await over?()
        await gesture.release()
        // The tile's copy settles (into its place, or back) before the next.
        try await UISuites().windowAtRest(ctx, "the tile's copy settled", in: w)
      }
      @MainActor func shown() -> [SetupPreviewSpec.Icon?] { Array(setup.previewSpec.favorites.dropFirst(first)) }
      /// The dragged copy fills place `slot` (its frame the place's, within 2 pt).
      @MainActor func copyFills(_ slot: Int, _ what: String) {
        let copy = E2EViewFrames.frame("setup.appDrag", in: w), place = E2EViewFrames.frame("setup.slot.\(slot)", in: w)
        let fits = copy.flatMap { c in place.map { p in
          abs(c.minX - p.minX) <= 2 && abs(c.minY - p.minY) <= 2 && abs(c.width - p.width) <= 2 && abs(c.height - p.height) <= 2
        } } ?? false
        ctx.expect(fits, "\(what): the copy \(copy.map { "\($0)" } ?? "none") fills place \(slot) \(place.map { "\($0)" } ?? "none")")
      }
      /// The window in Light and Dark, then Light again.
      @MainActor func captureLooks(_ name: String) async throws {
        for look in [ColorSchemeSetting.light, .dark] {
          setup.colorScheme = look
          try await UISuites().waitAppearance(ctx, in: w, dark: look == .dark)
          ctx.capture(w, "\(name)-\(look.rawValue)")
        }
        setup.colorScheme = .light
        try await UISuites().waitAppearance(ctx, in: w, dark: false)
      }
      setup.colorScheme = .light

      // GitHub onto the first free place: while it's over it, that place shows it (faded) and nothing is picked yet.
      try await drag("github", toSlot: first) {
        ctx.expectEqual(setup.previewSpec.dropSlot, first, "over the first free place: it lands there")
        ctx.expectEqual(shown().first, .asset("github"), "the preview shows it in that place")
        ctx.expect(setup.pickedApps.isEmpty, "nothing picked until it's dropped")
        copyFills(first, "over the first free place")
        try await captureLooks("setup-apps-drag-over")
      }
      ctx.expectEqual(setup.pickedApps, ["github"], "dropped: picked, as a click would")
      ctx.expect(setup.previewSpec.dropSlot == nil && setup.pickDrag == nil, "the drag is over")
      ctx.expectEqual(shown().first, .asset("github"), "it shows in the place it was dropped on")
      // Linear onto GitHub's place: it goes there, GitHub moves along one.
      try await drag("linear", toSlot: first) {
        ctx.expectEqual(setup.previewSpec.dropSlot, first, "over GitHub's place: it lands there")
        ctx.expectEqual(Array(shown().prefix(2)), [.asset("linear"), .asset("github")], "GitHub makes room")
        copyFills(first, "over GitHub's place")
      }
      ctx.expectEqual(setup.pickedApps, ["linear", "github"], "Linear in GitHub's place, GitHub after it")
      // Notion onto the last place: after the picks (no gap), the first free place.
      try await drag("notion", toSlot: BrowserLibrary.defaultFavoriteLimit - 1) {
        ctx.expectEqual(setup.previewSpec.dropSlot, first + 2, "over the last place: it lands after the picks")
        copyFills(first + 2, "over the last place: the copy fills the place it lands in, not the one under the pointer")
      }
      ctx.expectEqual(setup.pickedApps, ["linear", "github", "notion"], "Notion after the picks")
      try await captureLooks("setup-apps-dropped")
      // A pick dragged from one place to the next across the gap between them: a place shows it all the way (no
      // blink to none), and it moves to the one it's let go over.
      do {
        let from = try await center("setup.app.notion", "Notion's tile")
        let second = try await center("setup.slot.\(first + 1)", "place \(first + 1)")
        let target = try await center("setup.slot.\(first)", "place \(first)")
        let gesture = await E2EDragGesture.begin(at: from, in: w)
        await gesture.move(to: second, duration: 0.5)
        await gesture.hover(0.2)
        ctx.expectEqual(setup.previewSpec.dropSlot, first + 1, "over the second place")
        var unlit: [Int] = []
        // 2 pt steps or less from center to center, so the gap (about 11 pt at this size) is crossed in several.
        let steps = max(24, Int((hypot(target.x - second.x, target.y - second.y) / 2).rounded(.up)))
        for k in 1...steps {
          let t = CGFloat(k) / CGFloat(steps)
          await gesture.move(to: NSPoint(x: second.x + (target.x - second.x) * t, y: second.y + (target.y - second.y) * t), duration: 0.02)
          if setup.previewSpec.dropSlot == nil { unlit.append(k) }
        }
        ctx.expectEqual(unlit, [], "crossing the gap, a place shows it at every step")
        await gesture.hover(0.2)
        await gesture.release()
        try await UISuites().windowAtRest(ctx, "the tile's copy settled", in: w)
      }
      ctx.expectEqual(setup.pickedApps, ["notion", "linear", "github"], "Notion moved to the first place")
      let column = try await center("setup.appsCount", "the picks' count")
      // Over a place, then off the places (back over the column, by the count): the copy fills the place, then is the
      // tile's size under the pointer again; let go there, nothing lands, nothing changes.
      do {
        let slackTile = try await ctx.visibleControl("setup.app.slack", in: w, "Slack's tile")
        let over = try await center("setup.slot.\(first)", "place \(first)")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: slackTile.midX, y: slackTile.midY), in: w)
        await gesture.move(to: over, duration: 0.5)
        await gesture.hover(0.3)
        copyFills(first, "Slack over the first place")
        await gesture.move(to: column, duration: 0.5)
        await gesture.hover(0.3)
        ctx.expectEqual(setup.previewSpec.dropSlot, nil, "off the places: no place shows it")
        let copy = E2EViewFrames.frame("setup.appDrag", in: w)
        ctx.expect(copy.map { abs($0.width - slackTile.width) <= 2 && abs($0.height - slackTile.height) <= 2 && $0.contains(column) } ?? false,
                   "off the places: the copy is the tile's size, under the pointer (\(copy.map { "\($0)" } ?? "none"))")
        await gesture.release()
        try await UISuites().windowAtRest(ctx, "the tile's copy settled", in: w)
      }
      ctx.expectEqual(setup.pickedApps, ["notion", "linear", "github"], "dropped off the places: nothing picked")
      if first > 0 {
        try await drag("slack", toSlot: 0) {
          ctx.expectEqual(setup.previewSpec.dropSlot, nil, "over an applet that was there before: no place shows it")
        }
        ctx.expectEqual(setup.pickedApps, ["notion", "linear", "github"], "dropped on an applet that was there before: nothing picked")
      }
      // Every place taken (by clicks, as before): one more dragged in is refused.
      for id in ["figma", "spotify", "whatsapp"].prefix(places - 3) {
        let choice = try ctx.unwrap(OnboardingSystem.appChoices.first { $0.id == id }, id)
        try await Self.click("setup.app.\(choice.icon)", choice.name, in: w, ctx)
      }
      ctx.expectEqual(setup.pickedApps.count, places, "every place taken")
      let full = setup.pickedApps
      try await drag("slack", toSlot: first) {
        ctx.expectEqual(setup.previewSpec.dropSlot, nil, "no place left: no place shows it")
      }
      ctx.expectEqual(setup.pickedApps, full, "no place left: nothing picked")
      // A click still unpicks.
      for id in full.dropFirst(3) {
        let choice = try ctx.unwrap(OnboardingSystem.appChoices.first { $0.id == id }, id)
        try await Self.click("setup.app.\(choice.icon)", choice.name, in: w, ctx)
      }
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      ctx.expectEqual(setup.pickedApps, ["notion", "github"], "a click on a picked tile unpicks it")
      _ = try await film?.finish()
      let before = Set(set.map(\.id))
      @MainActor func added() -> [String] {
        app.library.favorites(in: scope).filter { !before.contains($0.id) }.compactMap { $0.url?.host() }
      }
      // Return mid-drag: Pin 2 pages goes on (the step's key), and the drag ends with its page: its copy goes, nothing
      // stays lit, and letting go on the next page drops nothing.
      do {
        let from = try await center("setup.app.slack", "Slack's tile")
        let over = try await center("setup.slot.\(first + 2)", "place \(first + 2)")
        let gesture = await E2EDragGesture.begin(at: from, in: w)
        await gesture.move(to: over, duration: 0.5)
        await gesture.hover(0.2)
        ctx.expectEqual(setup.previewSpec.dropSlot, first + 2, "over the free place")
        E2EInput.pressNow(.returnKey, in: w)
        _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
        ctx.expect(setup.pickDrag == nil, "the drag ended with its page")
        await gesture.hover(0.1)
        await gesture.release()
        try await UISuites().windowAtRest(ctx, "the tile's copy settled", in: w)
        _ = await ctx.poll(timeout: 0.35) { E2EViewFrames.frame("setup.appDrag", in: w) == nil }
        ctx.expect(E2EViewFrames.frame("setup.appDrag", in: w) == nil, "no copy of Slack's tile left over the setup")
        ctx.expectEqual(setup.pickedApps, ["notion", "github"], "let go on the next page: nothing dropped")
      }
      ctx.expectEqual(added(), ["www.notion.so", "github.com"], "the picks became applets in the slots' order")
      // Back, GitHub dragged onto Notion's place: Continue puts the pinned pages in that order.
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps again")
      try await UISuites().windowAtRest(ctx, "Pick your apps shown again", in: w)
      try await drag("github", toSlot: first)
      ctx.expectEqual(setup.pickedApps, ["github", "notion"], "GitHub in Notion's place")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(added(), ["github.com", "www.notion.so"], "the pinned pages follow the new order")
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    s.test("setup: a double-click on Continue or Back moves one step, not two",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-double@example.com", name: "Double Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      try await UISuites().windowAtRest(ctx, "Pick your apps shown", in: w)
      @MainActor func doubleClick(_ id: String, _ what: String) async throws {
        let frame = try await ctx.visibleControl(id, in: w, what)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w, clickCount: 2)
        try await UISuites().windowAtRest(ctx, "the page's move after \(what)", in: w)
      }
      try await doubleClick("setup.primary", "Continue on Pick your apps")
      ctx.expectEqual(setup.model.page, .passwords, "a double-click on Continue moves one page")
      setup.model.go(to: .appIcon)
      try await UISuites().windowAtRest(ctx, "Search your way shown", in: w)
      try await doubleClick("setup.primary", "Continue on Search your way")
      ctx.expectEqual(setup.model.page, .browsing, "a double-click on Continue moves one page: Browse in peace")
      try await doubleClick("setup.back", "Back on Browse in peace")
      ctx.expectEqual(setup.model.page, .appIcon, "a double-click on Back moves to the icon")
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    // While the card shows, the window moves by its empty space and by nothing else (`MainWindow.movesByBackground`,
    // `BackgroundPress`). AppKit's drag by the background (`isMovableByWindowBackground`) moved it from any view that
    // didn't say otherwise: Personal's color picker dragged the whole window. Posted input: the decision and the picker's
    // own drags (the window server moves a window only for real input: the spec after this one).
    s.test("setup: no control on Personal's page moves the window, its empty space does; a drag on the color picker, the intensity and the grain changes the theme",
           requires: [.fixtures, .shellDriver]) { ctx in
      let (app, w, _) = try await Self.openPersonalLook(ctx, email: "setup-press@example.com")
      let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
      ctx.expect(!w.isMovableByWindowBackground, "AppKit's drag by the background is off: it moved the window from the color picker")
      ctx.expect((w as? MainWindow)?.movesByBackground == true, "the card moves the window by its empty space")
      /// What's under `point`, and whether a press there moves the window.
      @MainActor func press(at point: NSPoint) -> (moves: Bool, hit: String) {
        guard let hit = frame.hitTest(point) else { return (false, "nothing") }
        return (BackgroundPress.movesWindow(from: hit), "\(type(of: hit))")
      }
      var controls = ["themePicker.canvas", "themePicker.intensity", "themePicker.grain", "themePicker.add",
                      "themePicker.appearance.light", "themePicker.appearance.dark", "setup.primary", "setup.later", "setup.back"]
      // The first page of presets (the default theme is a color).
      controls += CustomTheme.colorPresets.prefix(3).map { "themePicker.preset.\($0.name)" }
      for id in controls {
        let control = try await ctx.visibleControl(id, in: w, id)
        // Its middle and a point 2 pt in from its corner: a control's own parts (a dot, a glyph, a label) never move it.
        for point in [NSPoint(x: control.midX, y: control.midY), NSPoint(x: control.minX + 2, y: control.maxY - 2)] {
          let (moves, hit) = press(at: point)
          ctx.expect(!moves, "a press on \(id) leaves the window where it is", "at \(point): \(hit)")
        }
      }
      // The card's empty space: its left margin, the room between the picker and Continue, and the step dots (a
      // picture).
      let card = try await ctx.visibleControl("setup.card", in: w, "the setup card")
      let primary = try await ctx.visibleControl("setup.primary", in: w, "Continue")
      let steps = try await ctx.visibleControl("setup.steps", in: w, "the step dots")
      for (point, what) in [(NSPoint(x: card.minX + 12, y: card.midY), "the card's left margin"),
                            (NSPoint(x: primary.midX, y: primary.maxY + 7), "the room between the picker and Continue"),
                            (NSPoint(x: steps.midX, y: steps.midY), "the step dots")] {
        let (moves, hit) = press(at: point)
        ctx.expect(moves, "a press on \(what) moves the window", "at \(point): \(hit)")
      }

      // The picker's own drags change the theme, and the window stays.
      let start = w.frame
      let recorder = E2EVideoRecorder.isRequested ? E2EVideoRecorder(window: w, rect: Self.aroundWindow(w), fps: 30, seconds: 15) : nil
      @MainActor func drag(_ id: String, by d: CGFloat, changes: @MainActor (CustomTheme, CustomTheme) -> Bool) async throws {
        let control = try await ctx.visibleControl(id, in: w, id)
        let before = app.preferences.customTheme
        let from = Self.dragStart(id, control)
        let gesture = await E2EDragGesture.begin(at: from, in: w)
        await gesture.move(to: NSPoint(x: from.x + d, y: from.y - d / 2), duration: 0.5) { recorder?.pointer(at: $0) }
        await gesture.release()
        _ = await ctx.poll(timeout: 0.4) { changes(before, app.preferences.customTheme) }
        ctx.expect(changes(before, app.preferences.customTheme), "a drag on \(id) changes the theme")
        ctx.expect(w.frame == start, "a drag on \(id) leaves the window where it is", "\(start) → \(w.frame)")
      }
      try await drag("themePicker.canvas", by: 40) { $0.dots.first != $1.dots.first }
      try await drag("themePicker.intensity", by: -30) { $0.intensity != $1.intensity }
      try await drag("themePicker.grain", by: 30) { $0.grain != $1.grain }
      try await recorder?.finish(to: ctx.artifactDirectory.appendingPathComponent("setup-personal-drags-video"))
    }

    // The same with the real pointer, which the window server sees and moves windows for: a drag on the color picker
    // changed the color while the window followed the pointer.
    s.test("setup: with the real pointer, a drag on Personal's color picker changes the color and leaves the window where it is; a drag on the card's empty space moves it, and from behind another app brings Dew forward",
           requires: [.fixtures, .shellDriver, .foreground]) { ctx in
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real drags needed") }
      let (app, w, _) = try await Self.openPersonalLook(ctx, email: "setup-pointer@example.com")
      try await ctx.env.ensureForeground(w)
      try await UISuites().windowAtRest(ctx, "the window in front", in: w)
      let start = w.frame
      ctx.onCleanup { w.setFrame(start, display: true) }
      let recorder = E2EVideoRecorder.isRequested ? E2EVideoRecorder(window: w, rect: Self.aroundWindow(w), fps: 30, seconds: 15) : nil
      @MainActor func moved() -> String { "window \(start) → \(w.frame)" }

      // A 40 pt drag on each of the picker's controls: the theme changes, the window stays.
      for (id, changes) in [("themePicker.canvas", { (a: CustomTheme, b: CustomTheme) in a.dots.first != b.dots.first }),
                            ("themePicker.intensity", { $0.intensity != $1.intensity }),
                            ("themePicker.grain", { $0.grain != $1.grain })] as [(String, (CustomTheme, CustomTheme) -> Bool)] {
        let control = try await ctx.visibleControl(id, in: w, id)
        let before = app.preferences.customTheme
        await RealPointer.press(at: Self.dragStart(id, control), in: w, wobble: 40)
        _ = await ctx.poll(timeout: 0.4) { w.frame != start }
        ctx.expect(changes(before, app.preferences.customTheme), "a drag on \(id) changes the theme")
        ctx.expect(w.frame == start, "a drag on \(id) leaves the window where it is", moved())
        w.setFrame(start, display: true)
        await ctx.sleep(0.2)  // the pointer rests between drags
      }
      // The card's left margin: the window follows the pointer, 40 pt each way.
      let card = try await ctx.visibleControl("setup.card", in: w, "the setup card")
      let margin = NSPoint(x: card.minX + 12, y: card.midY)
      @MainActor func followed() -> Bool { abs(w.frame.minX - start.minX - 40) <= 2 && abs(w.frame.minY - start.minY + 40) <= 2 }
      await RealPointer.press(at: margin, in: w, wobble: 40)
      _ = await ctx.poll(timeout: 0.4) { followed() }
      ctx.expect(followed(), "a drag on the card's empty space moves the window with the pointer, 40 pt each way", moved())

      // The same with the Finder in front and Dew's window still over it: the drag moves the window and brings Dew
      // forward with its window key, as any click on a window does.
      w.setFrame(start, display: true)
      ctx.onCleanup { AppActivation.activate(ignoringOtherApps: true) }
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
        .first { !$0.isTerminated }, "the Finder")
      NSApp.yieldActivation(to: finder)
      _ = finder.activate()
      try await ctx.waitUntil("the Finder is in front", timeout: 5) { !NSApp.isActive }
      // The Finder's windows come forward with it: Dew's goes back on top of them (the Finder stays the active app).
      @MainActor func under() -> Int { NSWindow.windowNumber(at: w.convertPoint(toScreen: margin), belowWindowWithWindowNumber: 0) }
      let onTop = await ctx.poll(timeout: 3, interval: 0.2) {
        if under() != w.windowNumber { w.orderFrontRegardless() }
        return under() == w.windowNumber
      }
      let owner = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(under())) as? [[String: Any]])?
        .first?[kCGWindowOwnerName as String] as? String ?? "-"
      try ctx.require(onTop && !NSApp.isActive, "Dew behind the Finder, its window under the press",
                      "window there \(under()) (\(owner); this one \(w.windowNumber)), Dew active \(NSApp.isActive)")
      await RealPointer.press(at: margin, in: w, wobble: 40)
      ctx.expect(await ctx.poll(timeout: 2) { NSApp.isActive && w.isKeyWindow },
                 "from behind the Finder, a drag on the card's empty space brings Dew forward with its window key",
                 "Dew active \(NSApp.isActive), window key \(w.isKeyWindow)")
      ctx.expect(followed(), "from behind the Finder, the drag moves the window with the pointer, 40 pt each way", moved())
      try await recorder?.finish(to: ctx.artifactDirectory.appendingPathComponent("setup-personal-pointer-video"))
    }

    s.test("setup: an import that brings uBlock Origin Lite turned on starts Browse in peace with the ad blocker on, the ad already gone; off still turns it off, and Dew's own waits for the import's copy",
           requires: [.fixtures, .shellDriver]) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      try await E2EDew.signIn(ctx, email: "setup-blocker@example.com", name: "Blocker Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      let blockerBefore = extensions.currentAdBlocker
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        extensions.installsDefaultExtensions = false
        extensions.defaultsStore = nil
        extensions.dewAdBlockerWaitsForImport = false
        extensions.defaultInstallers[UBlockOriginLite.id] = nil
        extensions.model.cancelExpectedInstall(UBlockOriginLite.id)
        extensions.model.setDefaultAdBlocker(blockerBefore)
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      // A new profile's setting: Dew's own, not installed yet.
      extensions.model.setDefaultAdBlocker(ExtensionDefaults.builtIn)
      // A keyboard picked before (another setup, Settings, the account's): Browse in peace leaves it on Modern.
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      var picked = CommandSettings()
      picked.untouched = false
      env.settings.restore(picked)
      let keychain = E2EScriptedKeychain(answers: [FixtureChromeHome.safeStoragePassword])
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: keychain, ctx, uBlockOriginLite: true)
      setup.allowsDockChange = false
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.pick(.arc, setup, in: w, ctx)
      await setup.showWhatComesOver()
      setup.bringItOver()
      try await ctx.waitUntil("all moved in", timeout: 30) { setup.model.importStage == .done && setup.importFlow?.stage != .importing }
      let flow = try ctx.unwrap(setup.importFlow, "the import's flow")
      ctx.expect(flow.extensions.contains { $0.id == UBlockOriginLite.id && $0.isEnabled }, "uBlock Origin Lite comes over, on")
      // The pretend store lands nothing: the import's copy stays on its way in, as when it's still downloading.
      ctx.expect(extensions.model.adBlockerComesWithImport, "Dew's own waits for the import's copy")
      setup.leaveImport()
      setup.model.go(to: .browsing)
      _ = try await ctx.visibleControl("setup.page.browsing", in: w, "Browse in peace")
      // Past the rest before a pop: a blocker that starts on but isn't theirs would have popped the ad by now.
      _ = await ctx.poll(timeout: 2) {
        PreviewAdPage.popped || !setup.adBlockerOn || extensions.currentAdBlocker != ExtensionDefaults.builtIn
      }
      ctx.expect(setup.adBlockerOn && extensions.currentAdBlocker == ExtensionDefaults.builtIn, "starts on, the import's copy coming",
                 extensions.currentAdBlocker)
      ctx.expect(setup.previewSpec.page == .adDemo && setup.previewSpec.adBlocked, "the ad page, with the blocker on")
      ctx.expect(E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil && !PreviewAdPage.popped, "the ad already gone, no pop")
      ctx.capture(w, "setup-browsing-imported-blocker")
      ctx.expectEqual(env.settings.settings.shortcutMappingMode, .modern, "a changed keyboard stays on Modern")
      // Off and on again as today: the ad comes back with None, and pops with Dew's own.
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("off: the ad comes back", timeout: 2) { E2EViewFrames.frame("setup.adDemo.ad", in: w) != nil }
      ctx.expect(!setup.adBlockerOn && extensions.currentAdBlocker == ExtensionDefaults.off, "off is saved")
      try await Self.click("setup.basics.adBlocker", "the ad blocker's switch", in: w, ctx)
      try await ctx.waitUntil("on: the ad pops", timeout: 4) { E2EViewFrames.frame("setup.adDemo.ad", in: w) == nil }
      ctx.expectEqual(extensions.currentAdBlocker, ExtensionDefaults.builtIn, "on: Dew's own again")
      // Leaving with it on: no copy of Dew's own installs beside the import's (it would come without their settings).
      extensions.installsDefaultExtensions = true
      extensions.defaultsStore = E2EScriptedWebStore()
      let awaitsAccount = extensions.awaitsAccountExtensions
      extensions.awaitsAccountExtensions = { false }
      ctx.onCleanup { extensions.awaitsAccountExtensions = awaitsAccount }
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      try await ctx.waitUntil("past Browse in peace", timeout: 3) { setup.model.page != .browsing }
      ctx.expect(extensions.defaultInstallers[UBlockOriginLite.id] == nil && extensions.dewAdBlockerWaitsForImport,
                 "Dew's own waits for the import's copy instead of installing")
      // The import's copy didn't come: Dew's own installs then.
      extensions.importedAdBlockerDidNotLand(ImportedExtension(id: UBlockOriginLite.id, name: "uBlock Origin Lite"))
      ctx.expect(extensions.defaultInstallers[UBlockOriginLite.id] != nil, "not in: Dew's own installs")
      // No Set Up with Dew after it: its run would ask to sign in once the cleanup has logged out, a sign-in card over
      // the next test's setup.
      setup.setUpWithDew = false
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
      // Import from Browser later, at None: on for the import's copy, Dew's own waiting for it; the copy doesn't come,
      // so None again, with nothing installing in its place.
      extensions.defaultInstallers[UBlockOriginLite.id] = nil
      extensions.model.cancelExpectedInstall(UBlockOriginLite.id)
      extensions.model.setDefaultAdBlocker(ExtensionDefaults.off)
      let ubol = ImportedExtension(id: UBlockOriginLite.id, name: "uBlock Origin Lite")
      extensions.model.importBrings([ubol], fresh: true)
      ctx.expectEqual(extensions.currentAdBlocker, ExtensionDefaults.builtIn, "at None: on for the import's copy")
      extensions.installDewAdBlocker(announce: false)
      ctx.expect(extensions.dewAdBlockerWaitsForImport && extensions.defaultInstallers[UBlockOriginLite.id] == nil,
                 "Dew's own waits for it")
      extensions.importedAdBlockerDidNotLand(ubol)
      ctx.expect(extensions.currentAdBlocker == ExtensionDefaults.off && extensions.defaultInstallers[UBlockOriginLite.id] == nil,
                 "it didn't come: None again, nothing installs", extensions.currentAdBlocker)
      // The launch after a quit mid-import: Dew's own waits for the copy the resumed import brings, even before the
      // resume (a later launch step) has started.
      let toResume = extensions.importExtensionsToResume
      extensions.importExtensionsToResume = { [ubol] }
      ctx.onCleanup { extensions.importExtensionsToResume = toResume }
      extensions.model.setDefaultAdBlocker(ExtensionDefaults.builtIn)
      extensions.installDefaultsAtLaunch()
      try await ctx.waitUntil("the launch's look ran", timeout: 5) { !extensions.defaultsLaunchCheckWaits }
      ctx.expect(extensions.model.adBlockerComesWithImport && extensions.defaultInstallers[UBlockOriginLite.id] == nil,
                 "the launch waits for the resumed import's copy")
      extensions.model.importedAdBlockerDidNotLand()
      extensions.dewAdBlockerWaitsForImport = false
      extensions.installsDefaultExtensions = false
    }

    s.test("setup: a new account gets its card's look from its user id, on the Welcome card and in Settings › Account",
           requires: ui.union([.foreground])) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      // Sign-up: the server makes the account now.
      try await E2EDew.signIn(ctx, email: "setup-mascot@example.com", name: "Mascot Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.commandSystem?.env.modals.dismiss()
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let userID = try ctx.unwrap(backend.account.profile?.userID, "the new account's user id")
      let look = MemberMascot.look(for: userID), mascot = look.mascot
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      setup.model.go(to: .welcome)
      _ = try await ctx.visibleControl("setup.memberName", in: w, "the member card's name")
      // The art drawn is the account's own (by its key), on the card and then in Settings.
      _ = try await ctx.visibleControl("setup.mascot.\(mascot)", in: w, "the account's mascot (\(MemberMascot.name(mascot))) on the card")
      // In its own landscape and window shape.
      _ = try await ctx.visibleControl("setup.landscape.\(look.landscape.rawValue)", in: w, "the account's landscape on the card")
      _ = try await ctx.visibleControl("setup.window.\(look.window.rawValue)", in: w, "the account's window shape on the card")
      // The page's slide in settled, so the capture shows Welcome, not the page it left.
      try await UISuites().windowAtRest(ctx, "Welcome slid in", in: w)
      ctx.capture(w, "setup-welcome-mascot")
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
      await Self.waitForWindowToSettle(w, ctx)

      // Settings › Account: their member card on the left, with the same mascot, and who they are beside it.
      app.commandSystem?.env.modals.present(.accountPreferences(.account))
      _ = try await ctx.visibleControl("account.mascot.\(mascot)", in: w, "the same mascot on the member card in Settings › Account", timeout: 5)
      _ = try await ctx.visibleControl("account.landscape.\(look.landscape.rawValue)", in: w, "the same landscape in Settings › Account")
      _ = try await ctx.visibleControl("account.window.\(look.window.rawValue)", in: w, "the same window shape in Settings › Account")
      let card = try await ctx.visibleControl("account.memberCard", in: w, "the member card in Settings › Account")
      let name = try await ctx.visibleControl("account.name", in: w, "who they are")
      ctx.expect(card.maxX < name.minX, "the card stands left of the groups", "card \(card), name \(name)")
      try await UISuites().windowAtRest(ctx, "Settings › Account shown", in: w)
      ctx.capture(w, "account-mascot")
      // Download: a click saves the card's picture where downloads go, as a 512 × 848 px PNG named for them.
      let context = try ctx.unwrap(app.commandSystem?.env.context, "the command context")
      let savedFolder = context.downloadsFolder
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("card-download-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      context.downloadsFolder = folder
      ctx.onCleanup {
        context.downloadsFolder = savedFolder
        try? FileManager.default.removeItem(at: folder)
      }
      let download = try await ctx.visibleControl("account.card.download", in: w, "the card's download button")
      await E2EInput.click(at: NSPoint(x: download.midX, y: download.midY), in: w)
      let file = folder.appendingPathComponent(MemberCard.fileName(for: "Mascot Tester"))
      try await ctx.waitUntil("the card saved", timeout: 5) { FileManager.default.fileExists(atPath: file.path) }
      let picture = NSBitmapImageRep(data: (try? Data(contentsOf: file)) ?? Data())
      ctx.expectEqual(picture.map { "\($0.pixelsWide)×\($0.pixelsHigh)" }, "512×848", "the saved card's size")
      // Copy: the same picture on the clipboard (this Mac's clipboard comes back after).
      let savedClipboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
        item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
      }
      ctx.onCleanup {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(savedClipboard.map { pairs in
          let item = NSPasteboardItem()
          for (type, data) in pairs { item.setData(data, forType: type) }
          return item
        })
      }
      NSPasteboard.general.clearContents()
      let copy = try await ctx.visibleControl("account.card.copy", in: w, "the card's copy button")
      await E2EInput.click(at: NSPoint(x: copy.midX, y: copy.midY), in: w)
      try await ctx.waitUntil("the card copied", timeout: 5) { NSPasteboard.general.data(forType: .png) != nil }
      let copied = NSPasteboard.general.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
      ctx.expectEqual(copied.map { "\($0.pixelsWide)×\($0.pixelsHigh)" }, "512×848", "the copied card's size")
      ctx.expect(NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.count == 1, "pasting gives one image")
    }

    s.test("setup: opened again mid-setup, Pick your apps shows the apps it already added as picked and never adds one twice",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-again@example.com", name: "Again Tester")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      guard let scope = app.currentWorkspace?.editableFavoriteScope else {
        try ctx.skip("this profile's current workspace is private: nothing to pick")
      }
      let set = app.library.favorites(in: scope)
      ctx.onCleanup { for tab in app.library.favorites(in: scope) where !set.contains(where: { $0 === tab }) { app.library.removeFavorite(tab) } }
      @MainActor func hosts() -> [String] {
        app.library.favorites(in: scope).filter { tab in !set.contains { $0 === tab } }.compactMap { $0.url?.host() }
      }
      // The first run of setup: Start fresh, GitHub picked and added, then the app quits (a new setup stands in for the
      // relaunch: it starts over on the browsers page, knowing nothing of its picks).
      let first = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      first.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = first
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      try ctx.require(first.favoritePlaces >= 2, "two places for the picks", "\(first.favoritePlaces)")
      let places = first.favoritePlaces
      try await Self.click("setup.app.github", "GitHub", in: w, ctx)
      try await Self.click("setup.primary", "Add 1 app", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(hosts(), ["github.com"], "GitHub became an applet")
      app.onboarding = nil
      let again = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      again.allowsDockChange = false
      app.onboarding = again
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page again", timeout: 5)
      try await Self.click("setup.startFresh", "Start fresh again", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps again")
      ctx.expectEqual(again.pickedApps, ["github"], "GitHub, already an applet, shows picked")
      ctx.expectEqual(again.favoritePlaces, places, "the places count it as setup's, as before")
      ctx.capture(w, "setup-apps-again")
      // Picking it again does nothing new; Linear joins it; Continue adds Linear only.
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      ctx.expectEqual(again.newPickCount, 1, "Continue says \"Add 1 app\": GitHub is already there")
      try await Self.click("setup.primary", "Add 1 app", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(hosts().sorted(), ["github.com", "linear.app"], "Linear added, GitHub not twice")
      // And unpicking GitHub there takes it off, as before the relaunch.
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps, back")
      try await Self.click("setup.app.github", "GitHub", in: w, ctx)
      ctx.expectEqual(again.newPickCount, 0, "nothing new to add: Continue")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(hosts(), ["linear.app"], "unpicking GitHub took it off")
      again.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    s.test("setup: quit mid-setup and opened again, it picks up at the page reached, Start fresh's library in the preview; Back reaches the browsers",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-resume@example.com", name: "Resume Tester")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let first = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      first.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = first
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      ctx.expectEqual(first.store.load().resumePage, .passwords, "the page reached is kept")
      // The app quits; the next launch's setup reads the same folder.
      app.onboarding = nil
      let again = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx,
                                     directory: first.store.url.deletingLastPathComponent())
      again.allowsDockChange = false
      app.onboarding = again
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "Resumes after favorites", timeout: 5)
      ctx.expectEqual(again.model.page, .passwords, "resumes on the saved page")
      ctx.expectEqual(again.model.stepCount, Self.dots(again, apps: true), "Pick your apps stays on the path")
      ctx.expectEqual(again.model.step, 3, "the third dot")
      ctx.expect(again.startedFresh, "Start fresh remembered")
      ctx.capture(w, "setup-resumed")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Back to Pick your apps")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "Back to the browsers")
      again.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
      ctx.expect(again.store.load().completed && again.store.load().resumePage == nil, "done: nothing left to resume")
    }

    // Resuming after an import must not work Pick your apps' place out again from the library, which by then holds the
    // apps setup added: it would drop off the path (and a setup saved on it would reopen on the browsers).
    s.test("setup: quit after an import and its picked apps, opened again, Pick your apps is still on the path",
           requires: [.fixtures, .shellDriver]) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-resume-import@example.com", name: "Import Tester", newAccount: true)
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      guard app.library.favorites(for: app.currentWorkspace).isEmpty else {
        try ctx.skip("this profile has applets: Pick your apps isn't on an import's path")
      }
      let first = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      first.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = first
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.pick(.chrome, first, in: w, ctx)
      await first.showWhatComesOver()
      let flow = try ctx.unwrap(first.importFlow, "flow")
      // No Keychain on the way: what comes over without passwords.
      flow.selectedTypes.subtract([.passwords, .cookies])
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "what comes over")
      try await Self.click("setup.primary", "Bring it over", in: w, ctx)
      try await ctx.waitUntil("Chrome's tabs and history came in", timeout: 30) { first.model.importStage == .done && flow.stage != .importing }
      ctx.expect(first.model.showsApps, "Chrome brings no applets: Pick your apps on the path")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      try await Self.click("setup.app.github", "GitHub", in: w, ctx)
      try await Self.click("setup.primary", "Add 1 app", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites")
      // The app quits on Look; the next launch's setup reads the same folder.
      app.onboarding = nil
      let again = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx,
                                     directory: first.store.url.deletingLastPathComponent())
      again.allowsDockChange = false
      app.onboarding = again
      _ = try await ctx.visibleControl("setup.page.passwords", in: w, "After favorites", timeout: 5)
      ctx.expect(again.importLanded, "the import is remembered: the preview keeps the user's library")
      ctx.expectEqual(again.model.stepCount, Self.dots(again, apps: true), "Pick your apps still on the path, though the library has GitHub now")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Back to Pick your apps")
      ctx.expectEqual(again.pickedApps, ["github"], "GitHub shows picked")
      // Saved on Pick your apps itself, it reopens there (not on the browsers).
      app.onboarding = nil
      let third = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx,
                                     directory: first.store.url.deletingLastPathComponent())
      third.allowsDockChange = false
      app.onboarding = third
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps after a quit on it", timeout: 5)
      third.setUpWithDew = false
      third.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    s.test("setup: while macOS asks about the default browser, Back waits, the preview dims under “Answer macOS’s prompt”, and Not now goes on",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-default@example.com", name: "Default Tester")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      // Dew run from where the Dock doesn't keep apps: the welcome card doesn't offer it, and Let's go adds nothing.
      let dock = RecordingDock()
      dock.canAddApps = false
      let setup = try Self.makeSetup(app, dock: dock, keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.defaultBrowserForSnapshots = URL(fileURLWithPath: "/Applications/Safari.app")
      // macOS's prompt, held open until the test answers it ("Keep Safari": nothing changes).
      var answer: CheckedContinuation<Void, Never>?
      setup.askForDefault = { await withCheckedContinuation { answer = $0 } }
      ctx.onCleanup { answer?.resume() }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      setup.model.go(to: .defaultBrowser)
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Make it the default")
      try await Self.click("setup.primary", "Make Dew my default", in: w, ctx)
      try await ctx.waitUntil("macOS is asking", timeout: 3) { setup.askingForDefault && answer != nil }
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = await ctx.poll(timeout: 0.4) { setup.model.page != .defaultBrowser }
      ctx.expectEqual(setup.model.page, .defaultBrowser, "Back waits while macOS asks")
      ctx.expect(setup.previewSpec.overlay == .macOSAsking,
                 "the preview's picture of the prompt gives way to the dimmed window while the real one is up",
                 "\(String(describing: setup.previewSpec.overlay))")
      ctx.capture(w, "setup-default-asking")
      answer?.resume()
      answer = nil
      try await ctx.waitUntil("answered: declined", timeout: 3) { !setup.askingForDefault && setup.defaultDeclined }
      ctx.expect(setup.previewSpec.overlay == .defaultBrowserAlert(current: "Safari"), "the picture is back once it's answered")
      // Asked again and never answered: Not now goes on, macOS's prompt left to its answer.
      try await Self.click("setup.primary", "Make Dew my default", in: w, ctx)
      try await ctx.waitUntil("macOS is asking again", timeout: 3) { setup.askingForDefault && answer != nil }
      try await Self.click("setup.notNow", "Not now", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.welcome", in: w, "Not now: on to the welcome card")
      answer?.resume()
      answer = nil
      try await ctx.waitUntil("the late answer", timeout: 3) { !setup.askingForDefault }
      ctx.expect(!setup.defaultDeclined, "after Not now, a late no doesn't say declined")
      ctx.expect(!setup.offersKeepInDock && E2EViewFrames.frame("setup.keepInDock", in: w) == nil,
                 "not in an Applications folder: no Keep Dew in the Dock")
      try await Self.click("setup.primary", "Let's go", in: w, ctx)
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
      ctx.expect(dock.added.isEmpty, "Let's go didn't add Dew to the Dock", "\(dock.added)")
    }

    s.test("setup: a declined Keychain prompt says so on the page, Try again brings the passwords, the page never ends silently",
           requires: [.fixtures, .shellDriver]) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-keychain@example.com", name: "Keychain Tester")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      // Declined first, then allowed.
      let keychain = E2EScriptedKeychain(answers: [nil, FixtureChromeHome.safeStoragePassword])
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: keychain, ctx)
      setup.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.pick(.arc, setup, in: w, ctx)
      try await Self.click("setup.primary", "Continue with Arc", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "what comes over")
      let flow = try ctx.unwrap(setup.importFlow, "flow")
      try await Self.click("setup.primary", "Bring it over", in: w, ctx)
      try await ctx.waitUntil("the sidebar came in, passwords didn't", timeout: 30) {
        flow.stage != .importing && flow.problem?.kind == .keychainDeclined && setup.model.importStage == .done
      }
      ctx.expect(flow.summary?.workspaces == 3, "the spaces came in anyway")
      _ = try await ctx.visibleControl("setup.importProblem", in: w, "the page says what stayed out")
      _ = try await ctx.visibleControl("setup.callout.retry", in: w, "Try again")
      _ = try await ctx.visibleControl("setup.callout.continue", in: w, "Continue without")
      ctx.capture(w, "setup-keychain-declined")
      try await Self.click("setup.callout.retry", "Try again", in: w, ctx)
      // Read and saved, or already saved here by an earlier import (a browser's import keeps those, adding 0).
      try await ctx.waitUntil("passwords came over on a retry", timeout: 30) {
        flow.stage != .importing && flow.problem == nil && flow.summary?.succeeded.contains(.passwords) == true
      }
      ctx.expectEqual(keychain.asked, 2, "asked once more for the retry")
      ctx.expectEqual(flow.summary?.workspaces, 3, "the sidebar landed once, not again on the retry")
      ctx.expect(E2EViewFrames.frame("setup.importProblem", in: w) == nil, "nothing left to say")
    }

    s.test("setup: Chrome's data kept by macOS → its folder's Authorize panel; closed, the page offers Files & Folders, waits, then goes on",
           requires: [.fixtures, .shellDriver]) { ctx in
      let protects = ImportBrowser.macOSProtectsBrowserData
      ImportBrowser.macOSProtectsBrowserData = true
      ctx.onCleanup { ImportBrowser.macOSProtectsBrowserData = protects }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let importer = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.importer, "importer")
      let restore = SetupRestore(app: app)
      let opener = importer.openSystemSettings
      let authorize = importer.authorizeFolder
      var opened: [URL] = []
      var asked: [URL] = []
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        importer.openSystemSettings = opener
        importer.authorizeFolder = authorize
        importer.treatsFixtureHomeAsProtected = false
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      let favoritesBefore = app.library.favorites(for: app.currentWorkspace).count
      importer.treatsFixtureHomeAsProtected = true
      importer.openSystemSettings = { opened.append($0) }
      // The user closes the folder panel without Authorize.
      importer.authorizeFolder = { folder, _ in
        asked.append(folder)
        await ctx.sleep(0.8)  // the panel up a moment before it's closed
        return false
      }
      let chrome = importer.locator.dataDirectory(for: .chrome)
      try FixtureChromeHome.addWorkProfile(to: chrome)
      let profilesBefore = Set(app.library.profiles.map(\.id))
      ctx.onCleanup { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path) }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await ctx.waitUntil("the browsers found", timeout: 5) { !setup.sources.isEmpty }
      setup.chooseSource(.chrome)
      let flow = try ctx.unwrap(setup.importFlow, "flow")
      // Before access is taken away, the ordinary path still confirms the data once after profiles.
      await setup.showWhatComesOver()
      ctx.expectEqual(setup.model.importStage, .profiles, "readable profiles offered first")
      setup.continueFromProfiles()
      ctx.expectEqual(setup.model.importStage, .what, "review the data once")
      ctx.expect(flow.summary == nil && flow.progress == nil, "no early import")
      setup.goBack()
      ctx.expectEqual(setup.model.importStage, .profiles, "Back from data returns to profiles")
      setup.goBack()
      ctx.expectEqual(setup.model.importStage, .pick, "Back from profiles returns to browsers")
      setup.chooseSource(.arc)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
      setup.chooseSource(.chrome)
      ctx.expectEqual(flow.access, .needsBrowserData, "nothing of Chrome's read before going on")
      await setup.showWhatComesOver()
      if flow.selectedTypes.contains(.passwords) { flow.selectedTypes.subtract([.passwords, .cookies]) }
      ctx.expectEqual(flow.upcomingPrompts.first, .browserData, "the heads-up names the folder first")
      _ = try await ctx.visibleControl("setup.importHeadsUp", in: w, "the heads-up")
      ctx.capture(w, "setup-chrome-heads-up")
      try await Self.click("setup.primary", "Bring it over", in: w, ctx)
      try await ctx.waitUntil("the panel is up", timeout: 10) { flow.access == .authorizingFolder }
      ctx.capture(w, "setup-chrome-authorizing-folder")
      try await ctx.waitUntil("the panel closed: the page says so", timeout: 5) { flow.problem?.kind == .folderNotAuthorized }
      ctx.expectEqual(asked, [chrome], "one panel, on Chrome's data folder")
      ctx.expect(opened.isEmpty, "System Settings stays shut until asked", "\(opened)")
      _ = try await ctx.visibleControl("setup.importProblem", in: w, "what to do now")
      _ = try await ctx.visibleControl("setup.callout.retry", in: w, "Try again")
      ctx.capture(w, "setup-chrome-folder-not-authorized")
      try await Self.click("setup.callout.settings", "Open Settings", in: w, ctx)
      try await ctx.waitUntil("waiting for the switch", timeout: 10) { flow.access == .waitingForBrowserData }
      _ = try await ctx.visibleControl("setup.importWaiting", in: w, "what to do while it waits")
      let settings = try await ctx.visibleControl("setup.callout.settings", in: w, "Open Settings")
      let retry = try await ctx.visibleControl("setup.callout.retry", in: w, "Try again")
      let skip = try await ctx.visibleControl("setup.callout.continue", in: w, "Skip")
      // Three links crammed into one row would wrap "Continue without" onto a second line.
      ctx.expect(abs(settings.midY - retry.midY) < 1 && abs(retry.midY - skip.midY) < 1 && skip.height <= settings.height,
                 "the actions on one row, none wrapped", "\(settings) \(retry) \(skip)")
      try await ctx.waitUntil("the page waits on what comes over", timeout: 3) { setup.model.importStage == .what }
      ctx.expect(opened.last?.absoluteString.contains("Privacy_FilesAndFolders") == true, "Files & Folders opened", "\(opened)")
      ctx.capture(w, "setup-chrome-waiting")
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      try await ctx.waitUntil("profiles after Settings", timeout: 30) {
        setup.model.importStage == .profiles || setup.model.importStage == .done
      }
      ctx.expectEqual(setup.model.importStage, .profiles, "choose before importing")
      ctx.expect(flow.summary == nil && flow.progress == nil, "nothing imported")
      _ = try await ctx.visibleControl("setup.page.import.profiles", in: w, "Pick your profiles")
      try await UISuites().windowAtRest(ctx, "profiles settled", in: w)
      ctx.capture(w, "setup-chrome-authorized-profiles")
      let work = try ctx.unwrap(flow.profiles.first { $0.name == "Work" }, "Work")
      try await Self.click("setup.importProfile.\(work.name)", "untick Work", in: w, ctx)
      try await ctx.waitUntil("Work unticked") { !setup.isProfileOn(work) }
      try await UISuites().windowAtRest(ctx, "Personal settled", in: w)
      ctx.expectEqual(flow.includedProfiles.map(\.name), ["Personal"], "only Personal")
      ctx.capture(w, "setup-chrome-personal")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      try ctx.require(setup.model.importStage != .what, "Continue goes directly to the transfer")
      try await ctx.waitUntil("imported once the switch is on", timeout: 30) { setup.model.importStage == .done && flow.stage != .importing }
      ctx.expectEqual(Set(app.library.profiles.map(\.id)), profilesBefore, "no Work profile")
      ctx.expect(!app.library.isShelved(URL(string: "https://wiki.work-e2e.example.com/")!), "no Work wiki")
      ctx.expect((flow.summary?.historyItems ?? 0) > 0, "history came in")
      ctx.expectEqual(setup.model.stepCount, Self.dots(setup, apps: favoritesBefore == 0), "Chrome brings no applets: Pick your apps unless the profile has some")
    }

    s.test("setup: SigmaOS here comes right after the default browser; nothing of it is read before Bring it over, then its folder's Authorize panel and Touch ID; its workspaces, pinned pages, Side Pages, tags, passwords and history come over",
           requires: [.fixtures, .shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let importer = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.importer, "importer")
      let restore = SetupRestore(app: app)
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      // SigmaOS's container in the fixture home, kept from Dew as macOS keeps another app's: there, but not listable.
      let data = importer.locator.homeDirectory.appendingPathComponent("Library/Containers/\(SigmaOSStoreLocator.releaseBundleID)/Data")
      let folder = data.appendingPathComponent("Library/Application Support/SigmaOS")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data().write(to: folder.appendingPathComponent("Model.sqlite"))
      try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: data.path)
      // Its store as read (the reader has its own tests): two workspaces, a pinned page, a Side Page, a tag, history.
      let work = UUID(), home = UUID(), tag = UUID()
      let snapshot = SigmaOSSnapshot(sourceStoreUUID: "E2E-SIGMAOS", currentWorkspaceID: work, workspaces: [
        SigmaOSWorkspace(id: work, title: "Dew E2E Work", icon: "💼", tabs: [
          SigmaOSTab(id: UUID(), url: "https://example.com/pinned", title: "Pinned", pinned: true, pinnedURL: "https://example.com/pinned"),
          SigmaOSTab(id: UUID(), url: "https://example.com/page", title: "Page"),
        ]),
        SigmaOSWorkspace(id: home, title: "Dew E2E Home", icon: "🏡", tabs: [
          SigmaOSTab(id: UUID(), url: "https://example.org/", title: "Main"),
          SigmaOSTab(id: UUID(), url: "https://example.org/side", title: "Side", displayInSideView: true, list: .side),
        ]),
      ], history: [
        SigmaOSHistoryItem(url: "https://example.com/page", visitCount: 1, lastVisitTime: Date(), visits: [SigmaOSVisit(time: Date(), title: "Page")],
                           tagIDs: [tag]),
        SigmaOSHistoryItem(url: "https://example.org/", visitCount: 1, lastVisitTime: Date(), visits: [SigmaOSVisit(time: Date(), title: "Main")]),
      ], tags: [SigmaOSTag(id: tag, name: "Dew E2E tag", color: "blue")])
      var asked: [String] = []
      var touchID = 0
      var whileRunning: (rows: [String], waitTitle: String, headsUp: String)?
      let canUseTouchID = ImportSystem.canUseTouchID
      let saved = (importer.authorizeFolder, importer.readSigmaOS, importer.countSigmaOSPasswords, importer.bringOverSigmaOSPasswords)
      let folderRead = importer.defaults.object(forKey: SigmaOSFolderAccess.readKey)
      ctx.onCleanup {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data.path)
        app.onboarding = nil
        (importer.authorizeFolder, importer.readSigmaOS, importer.countSigmaOSPasswords, importer.bringOverSigmaOSPasswords) = saved
        importer.treatsFixtureHomeAsProtected = false
        ImportSystem.canUseTouchID = canUseTouchID
        importer.defaults.set(folderRead, forKey: SigmaOSFolderAccess.readKey)
        _ = app.library.removeShelfItems(app.library.shelves.filter { $0.title == "Dew E2E tag" }.map(\.id))
        await restore.restore()
        await Self.waitForWindowToSettle(w, ctx)
      }
      // Never read here: SigmaOS's folder isn't listed at the pick.
      SigmaOSFolderAccess.noteRefused(in: importer.defaults)
      importer.treatsFixtureHomeAsProtected = true
      // A Mac without Touch ID now (a Mac mini, or a laptop's lid closed): macOS asks for the Mac's password instead.
      ImportSystem.canUseTouchID = { false }
      // Authorize lets Dew list the folder from then on.
      importer.authorizeFolder = { folder, _ in
        asked.append(folder.standardizedFileURL.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        return true
      }
      importer.readSigmaOS = { locator in
        var scan = BrowserImportScan(browser: .sigmaOS, profiles: [])
        let data = locator.dataDirectory(for: .sigmaOS)
        guard !ImportFileAccess.listingRefused(data) else {
          scan.blocked = true
          return SigmaOSImportScanner.Result(scan: scan, dataDirectory: data)
        }
        // No extension folders in its container: none to add (the row stays, at 0).
        var counts = SigmaOSImportCounts(snapshot)
        counts.extensions = 0
        scan.sigmaOS = counts
        scan.counts = counts.kinds
        return SigmaOSImportScanner.Result(scan: scan, snapshot: snapshot, dataDirectory: data)
      }
      // The pictures, light and dark: at 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`,
      // design rule P1).
      @MainActor func shot(_ name: String) async throws {
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, name, always: true)
      }
      importer.countSigmaOSPasswords = { 2 }
      importer.bringOverSigmaOSPasswords = {
        touchID += 1
        whileRunning = (setup.importRows.map(\.id), ImportSystem.touchIDWaitTitle(), ImportSystem.touchIDHeadsUp().title)
        try? await shot("setup-sigmaos-password")
        return .brought(2)
      }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await PixelScreen.moveToTwoX(w, ctx)
      try await ctx.waitUntil("SigmaOS is found", timeout: 5) { setup.sources.contains { $0.browser == .sigmaOS } }
      let first = try ctx.unwrap(setup.sources.first, "a source")
      let place = first.isDefault && first.hasData && first.browser != .sigmaOS ? 1 : 0
      ctx.expectEqual(setup.sources.firstIndex { $0.browser == .sigmaOS }, place,
                      "right after the default browser: \(setup.sources.map(\.browser))")
      try await shot("setup-sigmaos-pick")

      setup.chooseSource(.sigmaOS)
      let flow = try ctx.unwrap(setup.importFlow, "flow")
      ctx.expectEqual(flow.access, .needsBrowserData, "SigmaOS's folder is asked for at Bring it over")
      // Before macOS 27 macOS asks first, so the heads-up says Allow first: its picture, then back to this Mac's macOS.
      let protects = ImportBrowser.macOSProtectsBrowserData
      ImportBrowser.macOSProtectsBrowserData = false
      ctx.onCleanup { ImportBrowser.macOSProtectsBrowserData = protects }
      await setup.showWhatComesOver()
      _ = try await ctx.visibleControl("setup.importHeadsUp", in: w, "the heads-up before macOS 27")
      try await shot("setup-sigmaos-heads-up-before-27")
      ImportBrowser.macOSProtectsBrowserData = protects
      setup.goBack()
      try await ctx.waitUntil("back at the pick", timeout: 3) { setup.model.importStage == .pick }
      await setup.showWhatComesOver()
      ctx.expect(asked.isEmpty && flow.sigmaOS == nil, "nothing of SigmaOS read before Bring it over")
      let rows = ["workspaces", "pinned", "splits", "tags", "passwords", "history", "extensions"]
      ctx.expectEqual(setup.importRows.map(\.id), rows, "its rows before the count: Side Pages too, so none moves once read")
      ctx.expect(setup.importRows.allSatisfy { $0.count == nil }, "no counts before the read")
      ctx.expectEqual(flow.upcomingPrompts, [.browserData, .touchID], "the folder first, then Touch ID for the passwords")
      _ = try await ctx.visibleControl("setup.importHeadsUp", in: w, "the heads-up")
      try await shot("setup-sigmaos-heads-up")

      try await Self.click("setup.primary", "Bring it over", in: w, ctx)
      try await ctx.waitUntil("brought over", timeout: 30) { setup.model.importStage == .done && flow.stage != .importing }
      ctx.expectEqual(asked, [data.standardizedFileURL.path], "one Authorize panel, on SigmaOS's Data folder")
      ctx.expectEqual(touchID, 1, "Touch ID once, for the passwords")
      ctx.expectEqual(whileRunning?.rows, rows, "the same rows while it runs")
      ctx.expectEqual(whileRunning?.waitTitle, "Waiting", "no Touch ID: the button says only Waiting")
      ctx.expectEqual(whileRunning?.headsUp, "Your Mac will ask for your password", "no Touch ID: the Mac's password")
      let summary = try ctx.unwrap(flow.summary, "what came over")
      ctx.expectEqual([summary.workspaces, summary.pinnedPages, summary.sidePages, summary.shelves, summary.historyItems, summary.passwords],
                      [2, 1, 1, 1, 2, 2], "every row came over")
      ctx.expect(flow.problem == nil, "nothing left out", "\(String(describing: flow.problem))")
      ctx.expect(app.library.workspaces.contains { $0.title == "Dew E2E Work" }, "its workspace is in the sidebar's list")
      ctx.expect(app.library.shelves.contains { $0.title == "Dew E2E tag" }, "its tag is a shelf")
      ctx.expectEqual(setup.importRows.map(\.id), rows, "the same rows once in")
      _ = try await ctx.visibleControl("setup.page.import.transfer", in: w, "All moved in")
      try await shot("setup-sigmaos-done")

      ctx.expect(SigmaOSFolderAccess.wasRead(in: importer.defaults), "its folder read once: listed at the next pick")

      // The Import window after setup: SigmaOS's row among the browsers (no longer in More browsers), then its page, the
      // folder listed at the pick now that it was read once: counted, no heads-up, as the other browsers'.
      app.onboarding = nil
      await Self.waitForWindowToSettle(w, ctx)
      w.setContentSize(NSSize(width: 1200, height: 760))
      try await PixelScreen.moveToTwoX(w, ctx)
      importer.presentImport()
      _ = try await ctx.visibleControl("import.row.sigmaos", in: w, "SigmaOS's row, before More browsers", timeout: 5)
      try await shot("import-sigmaos-chooser")
      importer.dismiss()
      try await UISuites().windowAtRest(ctx, "the import closed", in: w)
      // With Touch ID: its heads-up says so.
      ImportSystem.canUseTouchID = { true }
      ctx.expectEqual(ImportSystem.touchIDHeadsUp().title, "Your Mac will ask for Touch ID", "Touch ID's heads-up")
      ctx.expectEqual(ImportSystem.touchIDWaitTitle(), "Waiting for Touch ID", "and its button")
      importer.presentImport(browser: .sigmaOS)
      try await ctx.waitUntil("SigmaOS's page, counted", timeout: 10) {
        importer.currentFlow.map {
          $0.browser == .sigmaOS && $0.stage == .confirm && $0.access == .ready && !$0.scanning && $0.kind(of: .session)?.count != nil
        } ?? false
      }
      ctx.expectEqual(importer.currentFlow?.upcomingPrompts, [.touchID], "no folder heads-up once allowed, only Touch ID's")
      ctx.expectEqual(asked.count, 1, "no second Authorize panel")
      try await shot("import-sigmaos-what")
      importer.dismiss()
      try await UISuites().windowAtRest(ctx, "the import closed", in: w)

      // Taken back since (App Protection, or Privacy & Security): the pick's listing is refused, not asked. The heads-up
      // comes back, nothing is read, and the read is forgotten.
      try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: data.path)
      importer.presentImport(browser: .sigmaOS)
      let again = try ctx.unwrap(importer.currentFlow, "SigmaOS's page again")
      await again.accessCheck?.value
      ctx.expectEqual(again.access, .needsBrowserData, "the heads-up again")
      ctx.expect(again.sigmaOS == nil && !again.scanning, "nothing of it read")
      ctx.expect(!SigmaOSFolderAccess.wasRead(in: importer.defaults), "the read forgotten: no listing at the next pick")
      importer.dismiss()
    }

    // The SigmaOS account's source, in Dew's own build.
    s.addTests(at: "setup.sigmaOSAccount")

    // Back from a wait went straight back to it (the page followed the flow every 150 ms), and a wait
    // went on behind the sign-in card after signing out (an inline flow counted as always on screen).
    s.test("setup: back, signing out (even signing back in) or going on while it waits for a switch stops the wait; nothing comes in behind",
           requires: [.fixtures, .shellDriver]) { ctx in
      let protects = ImportBrowser.macOSProtectsBrowserData
      ImportBrowser.macOSProtectsBrowserData = true
      ctx.onCleanup { ImportBrowser.macOSProtectsBrowserData = protects }
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let importer = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.importer, "importer")
      // An account made in this setup: signing back in keeps setup (a returning account ends it, and the import with it).
      try await E2EDew.signIn(ctx, email: "setup-wait@example.com", name: "Wait Tester", newAccount: true)
      // The account gate on (automation turns it off), so signing out puts up the sign-in card.
      let gate = app.enforcesAccountGate
      app.enforcesAccountGate = true
      let restore = SetupRestore(app: app)
      let opener = importer.openSystemSettings
      let authorize = importer.authorizeFolder
      ctx.onCleanup {
        app.enforcesAccountGate = gate
        app.onboarding = nil
        await restore.restore()
        importer.openSystemSettings = opener
        importer.authorizeFolder = authorize
        importer.treatsFixtureHomeAsProtected = false
        backend.account.logOut()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      importer.treatsFixtureHomeAsProtected = true
      importer.openSystemSettings = { _ in }
      // The folder panel closed each time: the wait is the Files & Folders fallback's.
      importer.authorizeFolder = { _, _ in false }
      let chrome = importer.locator.dataDirectory(for: .chrome)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
      ctx.onCleanup { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path) }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await ctx.waitUntil("the browsers found", timeout: 5) { !setup.sources.isEmpty }
      setup.chooseSource(.chrome)
      let flow = try ctx.unwrap(setup.importFlow, "flow")
      await setup.showWhatComesOver()
      if flow.selectedTypes.contains(.passwords) { flow.selectedTypes.subtract([.passwords, .cookies]) }
      @MainActor func waitInSettings() async throws {
        try await ctx.waitUntil("the panel closed", timeout: 10) { flow.problem?.kind == .folderNotAuthorized }
        setup.openSettings(for: .browserData)
        try await ctx.waitUntil("waiting for the switch", timeout: 10) { flow.access == .waitingForBrowserData }
        try await ctx.waitUntil("the page waits on what comes over", timeout: 3) { setup.model.importStage == .what }
      }
      @MainActor func bringItOverAndWait() async throws {
        try await Self.click("setup.primary", "Bring it over", in: w, ctx)
        try await waitInSettings()
      }
      try await bringItOverAndWait()

      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers again")
      _ = await ctx.poll(timeout: 0.5) { setup.model.importStage != .pick }
      ctx.expectEqual(setup.model.importStage, .pick, "the browsers stay (the page doesn't follow the flow back)")
      ctx.expect(flow.access != .waitingForBrowserData, "the wait stopped", "\(flow.access)")

      await setup.showWhatComesOver()
      try await bringItOverAndWait()
      backend.account.logOut()
      try await ctx.waitUntil("signed out: the sign-in card", timeout: 5) { app.requiresSignIn }
      try await ctx.waitUntil("signing out stopped the wait", timeout: 3) { flow.access != .waitingForBrowserData }
      // Signed back in before Dew comes back to the front: the old wait doesn't pick up where it was.
      try await E2EDew.signIn(ctx, email: "setup-wait@example.com", name: "Wait Tester")
      try await ctx.waitUntil("signed in again: setup", timeout: 5) { !app.requiresSignIn }
      ctx.expect(app.onboarding === setup, "setup is still up after signing back in")
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      _ = await ctx.poll(timeout: 1.5) { flow.stage == .importing || flow.summary != nil }
      ctx.expect(flow.stage != .importing && flow.summary == nil, "nothing came in by itself", "\(flow.stage)")
      ctx.expectEqual(flow.problem?.kind, .cancelled, "the page says the import was canceled (Try again brings it)")

      // Leaving the page forwards while it waits stopped nothing either.
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
      setup.retryImport()
      try await waitInSettings()
      setup.leaveImport()
      try await ctx.waitUntil("on the next page", timeout: 5) { setup.model.page != .importData }
      try await ctx.waitUntil("leaving the page stopped the wait", timeout: 3) { flow.access != .waitingForBrowserData }
    }

    s.test("setup: Chrome multi-profile import uses its own Pick your profiles stage with fixed button position",
           requires: ui) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let restore = SetupRestore(app: app)
      ctx.onCleanup {
        app.onboarding = nil
        await restore.restore()
        await Self.waitForWindowToSettle(w, ctx)
      }
      let setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
      setup.allowsDockChange = false
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup

      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.waitForSetupCard(w, app, ctx)
      try await Self.pick(.chrome, setup, in: w, ctx)
      let flow = try ctx.unwrap(setup.importFlow, "import flow")
      try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning }

      let chromeDir = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-chrome-profiles")
      let twoProfiles = [
        ImportProfile(name: "Personal (ada@example.com)", directory: chromeDir.appendingPathComponent("Default"), isDefault: true),
        ImportProfile(name: "Work — Engineering (alexandra.bennett@work.example.com)", directory: chromeDir.appendingPathComponent("Profile 1")),
      ]
      let fourProfiles = twoProfiles + [
        ImportProfile(name: "Design Systems & Brand Research", directory: chromeDir.appendingPathComponent("Profile 2")),
        ImportProfile(name: "Side Projects & Open Source", directory: chromeDir.appendingPathComponent("Profile 3")),
      ]
      let eightProfiles = fourProfiles + [
        ImportProfile(name: "Client Staging (qa-team@client.example.com)", directory: chromeDir.appendingPathComponent("Profile 4")),
        ImportProfile(name: "Marketing & Launch Analytics", directory: chromeDir.appendingPathComponent("Profile 5")),
        ImportProfile(name: "Finance & Operations", directory: chromeDir.appendingPathComponent("Profile 6")),
        ImportProfile(name: "Shopping & Travel", directory: chromeDir.appendingPathComponent("Profile 7")),
      ]

      @MainActor func applyProfiles(_ profiles: [ImportProfile]) {
        let scans = profiles.enumerated().map { index, profile in
          var scan = BrowserImportScan(browser: .chrome, profiles: profiles)
          scan.profile = profile
          scan.counts = [
            .bookmarks: 7 + index * 3,
            .passwords: index < 2 ? 2 : 1,
            .cookies: index == 0 ? 1 : 0,
            .history: 12 + index * 5,
            .extensions: index == 0 ? 1 : 0,
          ]
          return scan
        }
        flow.excludedProfiles = []
        flow.apply(scans)
      }

      @MainActor func waitForSettledPrimary(referenceX: CGFloat) async throws -> NSRect {
        try await ctx.waitUntil("the step's slide ended", timeout: 3) {
          let frames = E2EViewFrames.frames("setup.primary", in: w)
          return frames.count == 1 && abs(frames[0].minX - referenceX) < 0.5
        }
        return try await ctx.visibleControl("setup.primary", in: w, "primary button")
      }

      @MainActor func rectsMatch(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
          && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
      }

      // Reference: import.pick stage.
      let pickPrimary = try await ctx.visibleControl("setup.primary", in: w, "Continue with Chrome")
      let pickSteps = try ctx.unwrap(E2EViewFrames.frame("setup.steps", in: w), "pick steps")
      let pickCard = try ctx.unwrap(E2EViewFrames.frame("setup.card", in: w), "pick card")
      ctx.log("pick: card=\(NSStringFromRect(pickCard)) steps=\(NSStringFromRect(pickSteps)) primary=\(NSStringFromRect(pickPrimary))")

      // Continue's waits, with counts the test controls. All of this runs on the main actor, so a pending task only runs
      // once Continue is waiting on it: no race and no real waits.
      // Picked again while Continue waited (a new count replaced the one it waits on): that click is void.
      flow.profiles = []
      flow.profileScans = [:]
      flow.scanning = true
      flow.scanTask = Task { @MainActor in flow.scanTask = Task { @MainActor in } }
      await setup.showWhatComesOver()
      ctx.expectEqual(setup.model.importStage, .pick, "a Continue whose count was replaced leaves the browsers alone")

      // A folder macOS already lets Dew read: Continue waits for that check, then for the count it starts, and only
      // then picks the next stage (profiles still empty at the click must not mean What comes over).
      flow.scanning = false
      flow.scanTask = nil
      flow.accessCheck = Task { @MainActor in
        flow.scanning = true
        flow.scanTask = Task { @MainActor in
          applyProfiles(twoProfiles)
          flow.scanning = false
        }
      }
      await setup.showWhatComesOver()
      ctx.expectEqual(setup.model.importStage, .profiles, "Continue waits for the folder check and its count, then shows the profiles")

      // 2 profiles: button, header and card fit match import.pick; no scrollbar.
      _ = try await ctx.visibleControl("setup.page.import.profiles", in: w, "Pick your profiles")
      let profilesPrimary2 = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      let profilesBack = try ctx.unwrap(E2EViewFrames.frame("setup.back", in: w), "profiles back")
      let profilesSteps = try ctx.unwrap(E2EViewFrames.frame("setup.steps", in: w), "profiles steps")
      let card2 = try ctx.unwrap(E2EViewFrames.frame("setup.card", in: w), "2p card")
      let well2 = try ctx.unwrap(E2EViewFrames.frame("setup.importProfiles", in: w), "2p profiles well")
      ctx.log("profiles-2: card=\(NSStringFromRect(card2)) back=\(NSStringFromRect(profilesBack)) well=\(NSStringFromRect(well2)) primary=\(NSStringFromRect(profilesPrimary2))")
      ctx.expect(E2EViewFrames.frame("setup.importProfiles.scrollbar", in: w) == nil, "2 profiles: no scroll bar")
      ctx.expect(rectsMatch(profilesPrimary2, pickPrimary), "2 profiles: primary matches import.pick",
                 "profiles=\(NSStringFromRect(profilesPrimary2)) pick=\(NSStringFromRect(pickPrimary))")
      ctx.expect(abs(profilesSteps.midY - pickSteps.midY) < 0.5, "2 profiles: header matches import.pick",
                 "profiles=\(NSStringFromRect(profilesSteps)) pick=\(NSStringFromRect(pickSteps))")
      ctx.expect(abs(card2.height - Metrics.signInWindowSize.height) < 1 && card2.minY >= -0.5,
                 "2 profiles: fits 560 pt card", NSStringFromRect(card2))

      // 4 profiles: measure well and verify primary/card stay put; no scrollbar.
      applyProfiles(fourProfiles)
      try await ctx.waitUntil("4 profiles rendered", timeout: 3) {
        E2EViewFrames.frame("setup.importProfile.\(fourProfiles[3].name)", in: w) != nil
      }
      let card4 = try ctx.unwrap(E2EViewFrames.frame("setup.card", in: w), "4p card")
      let well4 = try ctx.unwrap(E2EViewFrames.frame("setup.importProfiles", in: w), "4p profiles well")
      let primary4 = try ctx.unwrap(E2EViewFrames.frame("setup.primary", in: w), "4p primary")
      ctx.log("profiles-4: card=\(NSStringFromRect(card4)) well=\(NSStringFromRect(well4)) primary=\(NSStringFromRect(primary4))")
      ctx.expect(E2EViewFrames.frame("setup.importProfiles.scrollbar", in: w) == nil, "4 profiles: no scroll bar")
      ctx.expect(abs(card4.height - Metrics.signInWindowSize.height) < 1 && card4.minY >= -0.5,
                 "4 profiles: fits 560 pt card", NSStringFromRect(card4))
      ctx.expect(rectsMatch(primary4, pickPrimary), "4 profiles: primary matches import.pick",
                 "4p=\(NSStringFromRect(primary4)) pick=\(NSStringFromRect(pickPrimary))")

      // Continue from 4 profiles -> What comes over: no profiles well, identical button & header frames.
      try await Self.click("setup.primary", "Continue from profiles", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "What comes over")
      let whatPrimary = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      let whatBack = try ctx.unwrap(E2EViewFrames.frame("setup.back", in: w), "what back")
      let whatSteps = try ctx.unwrap(E2EViewFrames.frame("setup.steps", in: w), "what steps")
      let whatCard = try ctx.unwrap(E2EViewFrames.frame("setup.card", in: w), "what card")
      ctx.log("what-4: card=\(NSStringFromRect(whatCard)) back=\(NSStringFromRect(whatBack)) steps=\(NSStringFromRect(whatSteps)) primary=\(NSStringFromRect(whatPrimary))")
      ctx.expect(E2EViewFrames.frame("setup.importProfiles", in: w) == nil, "What comes over has no profiles well")
      ctx.expect(rectsMatch(whatPrimary, pickPrimary), "what: primary matches import.pick",
                 "what=\(NSStringFromRect(whatPrimary)) pick=\(NSStringFromRect(pickPrimary))")
      ctx.expect(rectsMatch(whatBack, profilesBack), "what: back matches import.profiles",
                 "what=\(NSStringFromRect(whatBack)) profiles=\(NSStringFromRect(profilesBack))")
      ctx.expect(abs(whatSteps.midY - pickSteps.midY) < 0.5, "what: header matches import.pick",
                 "what=\(NSStringFromRect(whatSteps)) pick=\(NSStringFromRect(pickSteps))")
      ctx.expect(abs(whatCard.height - Metrics.signInWindowSize.height) < 1 && whatCard.minY >= -0.5,
                 "what: fits 560 pt card", NSStringFromRect(whatCard))

      // Back returns to import.profiles; unticking a profile lowers the kinds' counts on import.what.
      let bookmarksAll = flow.kind(of: .bookmarks)?.count ?? 0
      try await Self.click("setup.back", "Back to profiles", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.profiles", in: w, "back on Pick your profiles")
      _ = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      ctx.expectEqual(setup.model.importStage, .profiles, "Back from what returns to profiles")
      ctx.expect(setup.model.isBack, "Back from what sets isBack")
      let second = fourProfiles[1]
      try await Self.click("setup.importProfile.\(second.name)", "untick second profile", in: w, ctx)
      try await ctx.waitUntil("second profile unticked", timeout: 2) { !setup.isProfileOn(second) }
      try await Self.click("setup.primary", "Continue after unticking", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "What comes over with 3 profiles")
      _ = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      let bookmarksThree = flow.kind(of: .bookmarks)?.count ?? 0
      ctx.expect(bookmarksThree < bookmarksAll, "unticking a profile reduces bookmark count on What comes over",
                 "all=\(bookmarksAll), three=\(bookmarksThree)")

      // Back twice: what -> profiles -> pick, with isBack == true on both moves.
      try await Self.click("setup.back", "Back to profiles again", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.profiles", in: w, "back on profiles")
      _ = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      ctx.expectEqual(setup.model.importStage, .profiles, "first back lands on profiles")
      ctx.expect(setup.model.isBack, "first back sets isBack")
      try await Self.click("setup.back", "Back to browsers", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "back on pick")
      _ = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      ctx.expectEqual(setup.model.importStage, .pick, "Back from profiles returns to pick")
      ctx.expect(setup.model.isBack, "Back from profiles sets isBack")

      // 8 profiles: fixed button & card, scrolling reveals the 7th row.
      applyProfiles(eightProfiles)
      try await Self.click("setup.primary", "Continue to 8 profiles", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.import.profiles", in: w, "8 profiles stage")
      let profilesPrimary8 = try await waitForSettledPrimary(referenceX: pickPrimary.minX)
      let card8 = try ctx.unwrap(E2EViewFrames.frame("setup.card", in: w), "8p card")
      let well8 = try ctx.unwrap(E2EViewFrames.frame("setup.importProfiles", in: w), "8p profiles well")
      let barTop = try ctx.unwrap(E2EViewFrames.frame("setup.importProfiles.scrollbar", in: w), "8p top scroll bar")
      ctx.log("profiles-8: card=\(NSStringFromRect(card8)) well=\(NSStringFromRect(well8)) barTop=\(NSStringFromRect(barTop)) primary=\(NSStringFromRect(profilesPrimary8))")
      ctx.expect(abs(card8.height - Metrics.signInWindowSize.height) < 1 && card8.minY >= -0.5,
                 "8 profiles: fits 560 pt card", NSStringFromRect(card8))
      ctx.expect(rectsMatch(profilesPrimary8, pickPrimary), "8 profiles: primary matches import.pick",
                 "8p=\(NSStringFromRect(profilesPrimary8)) pick=\(NSStringFromRect(pickPrimary))")
      let scrollPoint = NSPoint(x: well8.midX, y: well8.midY)
      for _ in 0..<3 {
        for step in 0..<8 {
          let phase: NSEvent.Phase = step == 0 ? .began : (step == 7 ? .ended : .changed)
          E2EInput.scroll(dy: -60, at: scrollPoint, in: w, phase: phase)
          await ctx.sleep(0.04)  // a trackpad's pace
        }
        await ctx.sleep(0.25)  // a pause between swipes
      }
      let seventh = eightProfiles[6]
      let eighth = eightProfiles[7]
      try await ctx.waitUntil("8p scrolled: revealed \(seventh.name) and \(eighth.name)", timeout: 3) {
        (E2EViewFrames.visibleFrame("setup.importProfile.\(seventh.name)", in: w).map { $0.height >= 20 } ?? false)
          && (E2EViewFrames.visibleFrame("setup.importProfile.\(eighth.name)", in: w).map { $0.height >= 20 } ?? false)
      }
      try await UISuites().windowAtRest(ctx, "8p scrolled, settled", in: w)
      let barEnd = try ctx.unwrap(E2EViewFrames.frame("setup.importProfiles.scrollbar", in: w), "8p end scroll bar")
      ctx.log("profiles-8-scrolled: barEnd=\(NSStringFromRect(barEnd))")
      ctx.expect(barEnd.minY < barTop.minY - 50, "scroll bar moves to bottom of track",
                 "top=\(NSStringFromRect(barTop)) end=\(NSStringFromRect(barEnd))")

      // With keyboard navigation on (System Settings › Keyboard), Tab walks Back, the rows in their order (scrolled out
      // of view or not) and Continue, round again; a row it reaches shows whole once the list settles.
      guard NSApp.isFullKeyboardAccessEnabled else {
        ctx.log("keyboard navigation is off on this Mac: the Tab walk isn't checked")
        return
      }
      @MainActor func focusedLabel() -> String? {
        if let view = w.firstResponder as? NSView, view.isAccessibilityElement(), let label = view.accessibilityLabel(), !label.isEmpty { return label }
        let focused = NSApp.perform(NSSelectorFromString("accessibilityFocusedUIElement"))?.takeUnretainedValue()
        return (focused as? NSAccessibilityProtocol)?.accessibilityLabel()
      }
      let expected = ["Back"] + eightProfiles.map(\.name) + ["Continue"]
      var walked: [String] = []
      for _ in 0..<(expected.count + 2) {
        await E2EInput.press(.tab, in: w)
        _ = await ctx.poll(timeout: 0.35) { focusedLabel() != walked.last }
        let label = focusedLabel() ?? "none"
        walked.append(label)
        if let profile = eightProfiles.first(where: { label.contains($0.name) }) {
          _ = await ctx.poll(timeout: 0.35) { (E2EViewFrames.visibleFrame("setup.importProfile.\(profile.name)", in: w)?.height ?? 0) >= 43 }
          let shown = E2EViewFrames.visibleFrame("setup.importProfile.\(profile.name)", in: w)
          ctx.expect((shown?.height ?? 0) >= 43, "Tab on \(profile.name): the row shows whole", shown.map(NSStringFromRect) ?? "not shown")
        }
      }
      ctx.log("Tab walk: \(walked)")
      // The stops are views, so a walk read as none is a broken Tab, not an unreadable focus.
      let start = try ctx.unwrap(walked.firstIndex { $0.contains("Back") }, "Tab reaches Back")
      let round = (0..<expected.count).map { walked[(start + $0) % walked.count] }
      ctx.expect(walked.count >= start + expected.count && zip(round, expected).allSatisfy { $0.contains($1) },
                 "Tab: Back, the rows in their order, then Continue", "\(walked)")
      ctx.expect(walked.count > start + expected.count && walked[start + expected.count].contains("Back"),
                 "Tab from Continue goes round to Back", "\(walked)")
      // Shift-Tab goes back one, round from Back to Continue.
      let last = try ctx.unwrap(walked.last.flatMap { label in expected.firstIndex { label.contains($0) } }, "the walk ends on a stop")
      let previous = expected[(last + expected.count - 1) % expected.count]
      await E2EInput.press(.tab, modifiers: .shift, in: w)
      _ = await ctx.poll(timeout: 0.35) { focusedLabel()?.contains(previous) == true }
      ctx.expect(focusedLabel()?.contains(previous) == true, "Shift-Tab from \(expected[last]) goes to \(previous)", focusedLabel() ?? "none")
    }
  }
}

/// The Chrome Web Store as Setup's test sees it: slow, then unreachable (nothing installs, nothing is fetched).
@MainActor
private final class SetupSlowStore: WebStoreInstalling {
  func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) { (false, "error:offline") }
  func currentManifest(_ id: String) async -> WebStoreManifest.Lookup {
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    return .unreachable
  }
  func permissionWarnings(forManifest manifest: String) async -> [String]? { nil }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// What the setup flow's suite (Testing/Suites/SetupFlowTests.swift) names, under the app's own: the sign-in's toast
// rule (`postsSignedInToast`) and the preview's spec (`previewSpec`).

typealias SignInModalView = SignInModal

extension OnboardingSystem {
  /// The app on the right, as the page shows it: the app's (`appPreviewSpec`).
  var previewSpec: SetupPreviewSpec { appPreviewSpec }
}

/// The agents page's part of setup's tests, set by the build that has the page (nil in one without it): `fixAgents` fixes
/// the agents it shows as found, for the walk's captures; `passwords` checks the Passwords page's extra rows,
/// `agentsPage` walks Your AI, the plans and agents pages and leaves them, and `signedOut` checks them without an
/// account.
@MainActor
enum SetupFlowAgents {
  typealias Check = @MainActor (OnboardingSystem, NSWindow, E2EContext) async throws -> Void
  static var fixAgents: (@MainActor (OnboardingSystem) -> Void)?
  static var passwords: Check?
  static var agentsPage: Check?
  static var signedOut: Check?
}
