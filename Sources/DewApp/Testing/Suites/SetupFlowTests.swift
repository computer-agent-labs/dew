import AppKit
import DewCore

/// The setup after sign-in, in the card (`SetupView`): page by page with the pointer, what each
/// page sets, and the window going back to the browser's frame at the end. `SetupImportFixture` stands in for Arc, so
/// no browser on the Mac is read; the Dock and the default browser are never touched.
extension DewAccountSuites {
  /// Everything a setup run changes, put back afterwards.
  @MainActor
  struct SetupRestore {
    let app: AppState
    let colorScheme: ColorSchemeSetting
    let search: SearchEngine
    let mode: ShortcutMappingMode
    let singleKeys: Bool
    let rename: Bool?
    let previews: Bool?
    let workspace: Workspace?
    let applets: Set<UUID>

    init(app: AppState) {
      self.app = app
      let settings = app.commandSystem?.env.settings.settings
      colorScheme = app.preferences.colorScheme
      search = settings?.preferredSearchEngine ?? .google
      mode = settings?.shortcutMappingMode ?? .modern
      singleKeys = settings?.enableSingleKeyShortcuts ?? true
      rename = app.backend?.dewAgentSettings.magicRename
      previews = app.backend?.dewAgentSettings.magicPreviews
      workspace = app.currentWorkspace
      applets = Set(app.library.allApplets.map(\.id))
    }

    func restore() {
      app.colorScheme = colorScheme
      if let env = app.commandSystem?.env {
        env.settings.settings.preferredSearchEngine = search
        env.setMappingMode(mode)
        env.settings.settings.enableSingleKeyShortcuts = singleKeys
      }
      if let rename { app.backend?.dewAgentSettings.magicRename = rename }
      if let previews { app.backend?.dewAgentSettings.magicPreviews = previews }
      for tab in app.library.allApplets where !applets.contains(tab.id) { app.library.removeApplet(tab) }
      if let workspace, app.library.workspaces.contains(where: { $0 === workspace }) {
        app.actions.goToWorkspace(workspace, userInitiated: false)
      }
    }
  }

  /// A Dock that records what setup asks of it.
  @MainActor
  final class RecordingDock: SetupDock {
    var added: [URL] = []
    func contains(_ appURL: URL, bundleID: String?) -> Bool { added.contains(appURL) }
    func add(_ appURL: URL, bundleID: String?) -> Bool {
      added.append(appURL)
      return true
    }
  }

  /// A setup on a throwaway state folder with `fixture` as its importer, in `app`'s window.
  @MainActor
  static func makeSetup(_ app: AppState, fixture: SetupImportFixture, dock: RecordingDock) throws -> (OnboardingSystem, URL) {
    guard let commands = app.commandSystem else { throw E2ESkip(description: "no command system") }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-e2e-\(UUID().uuidString)")
    let setup = OnboardingSystem(commands: commands, importer: fixture, userDataDirectory: directory)
    setup.attach(to: app)
    setup.allowsDefaultBrowserChange = false
    setup.startsWalkthroughOnCompletion = false
    setup.dock = dock
    return (setup, directory)
  }

  @MainActor
  static func click(_ id: String, _ what: String, in w: NSWindow, _ ctx: E2EContext) async throws {
    let frame = try await ctx.visibleControl(id, in: w, what)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
  }

  func addSetupTests(_ s: E2ESuite) {
    let ui: Set<E2ERequirement> = [.fixtures, .shellDriver, .foreground]

    s.test("setup: the Arc path in the card, five steps; the import lands, each page's choice applies, Let's go back to the browser frame",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
      try await E2EDew.signIn(ctx, email: "setup-arc@example.com", name: "Setup Tester")
      let restore = SetupRestore(app: app)
      let frame = w.frame
      let fixture = SetupImportFixture(app: app)
      fixture.step = 0.1
      let dock = RecordingDock()
      let (setup, directory) = try Self.makeSetup(app, fixture: fixture, dock: dock)
      var finished = 0
      let finish = setup.onFinished
      setup.onFinished = { finished += 1; finish() }
      ctx.onCleanup {
        app.onboarding = nil
        fixture.undo()
        restore.restore()
        backend.account.logOut()
        try? FileManager.default.removeItem(at: directory)
        await Self.waitForWindowToSettle(w, ctx)
      }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup

      // The browsers: the window is the card, Arc (the default) picked, five steps.
      try await ctx.waitUntil("the window is the 940 × 560 card", timeout: 4) {
        controller.showsSignInCard && w.contentView?.bounds.size == Metrics.signInWindowSize
      }
      ctx.expect(!w.styleMask.contains(.resizable), "the setup card isn't resizable")
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      _ = try await ctx.visibleControl("setup.source.arc", in: w, "Arc's row")
      ctx.expectEqual(setup.selectedSourceID, "arc", "the default browser is picked")
      ctx.expectEqual(setup.model.stepCount, 5, "Arc brings its favorites as applets: five steps, no Pick your apps")
      ctx.expect(E2EViewFrames.frame("setup.moreSources", in: w) != nil, "the rest under More browsers")
      ctx.capture(w, "setup-import-pick")
      let continueFrame = try await ctx.visibleControl("setup.primary", in: w, "Continue with Arc")
      await E2EInput.click(at: NSPoint(x: continueFrame.midX, y: continueFrame.midY), in: w)

      // What comes over: Arc's rows, extensions unticked, the main action in the same place.
      _ = try await ctx.visibleControl("setup.page.import.what", in: w, "what comes over")
      try await ctx.waitUntil("Arc's rows", timeout: 3) { !setup.items.isEmpty }
      _ = try await ctx.visibleControl("setup.importItem.spaces", in: w, "Spaces → Workspaces")
      ctx.expect(!setup.selectedKinds.contains(.extensions) && setup.selectedKinds.contains(.sidebar), "the sidebar ticked, extensions not")
      ctx.expectEqual(setup.upcomingPermission, .keychain, "the password heads-up shows before macOS asks")
      let bring = try await ctx.visibleControl("setup.primary", in: w, "Bring it over")
      ctx.expect(abs(bring.midY - continueFrame.midY) < 1, "the main action keeps its place from step to step")
      ctx.expect(setup.previewSpec.badges && !setup.previewSpec.highlights.isEmpty, "the preview marks where each row lands")
      ctx.capture(w, "setup-import-what")
      await E2EInput.click(at: NSPoint(x: bring.midX, y: bring.midY), in: w)
      try await ctx.waitUntil("all moved in", timeout: 10) { setup.model.importStage == .done }
      ctx.expect(fixture.createdWorkspaceIDs.count >= 3, "Arc's spaces became workspaces", "\(fixture.createdWorkspaceIDs.count)")
      let applets = setup.result?.appletsAdded ?? 0
      ctx.expectEqual(setup.model.stepCount, applets > 0 ? 5 : 6, "Pick your apps comes only when no applets came over")
      ctx.expect(setup.previewSpec.checkBadges && !setup.previewSpec.highlights.isEmpty && setup.previewSpec.page == .newPage,
                 "the preview shows the user's library, its rings and badges green")
      ctx.expect(!setup.model.canGoBack && E2EViewFrames.frame("setup.back", in: w) == nil, "no way back from a finished import")
      ctx.capture(w, "setup-import-done")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      if setup.model.page == .apps { try await Self.click("setup.skipApps", "Skip for now", in: w, ctx) }

      // Look: Dark applies at once.
      _ = try await ctx.visibleControl("setup.page.look", in: w, "Look")
      try await Self.click("setup.look.dark", "Dark", in: w, ctx)
      try await ctx.waitUntil("Dark applies", timeout: 2) { app.preferences.colorScheme == .dark }
      ctx.capture(w, "setup-look-dark")
      try await Self.click("setup.look.light", "Light", in: w, ctx)
      try await ctx.waitUntil("Light applies", timeout: 2) { app.preferences.colorScheme == .light }
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // The basics: each value is a menu of the real choices; picking one sets it.
      _ = try await ctx.visibleControl("setup.page.basics", in: w, "The basics")
      for id in ["search", "passwords", "adBlocker", "ai", "shortcuts"] {
        _ = try await ctx.visibleControl("setup.basics.\(id)", in: w, "the \(id) value")
      }
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      setup.setSearchEngine(.duckDuckGo)
      setup.setShortcutMode(.traditional)
      if setup.aiOn { try await Self.click("setup.basics.ai", "AI's switch", in: w, ctx) }
      try await ctx.waitUntil("AI's switch turns it off", timeout: 2) { !setup.aiOn }
      ctx.expectEqual(env.settings.settings.preferredSearchEngine, .duckDuckGo, "search engine")
      ctx.expectEqual(env.settings.settings.shortcutMappingMode, .traditional, "shortcut mode")
      ctx.expect(backend.dewAgentSettings.magicRename == false && backend.dewAgentSettings.magicPreviews == false, "AI off: rename and previews")
      if case .lazySearch(let search) = setup.previewSpec.overlay {
        ctx.expect(search.search == "DuckDuckGo" && !search.ai, "Lazy Search shows the picks",
                   "\(search)")
      } else {
        ctx.expect(false, "Lazy Search shows over the page on The basics")
      }
      ctx.capture(w, "setup-basics")
      try await Self.click("setup.primary", "Continue", in: w, ctx)

      // Default browser: never changed in a test; Not now moves on.
      _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Default browser")
      ctx.expectEqual(setup.model.step, applets > 0 ? 4 : 5, "Default browser's step: after Look and The basics")
      if setup.dewIsDefault {
        try await Self.click("setup.primary", "Continue", in: w, ctx)
      } else {
        ctx.expect(E2EViewFrames.frame("setup.currentDefault", in: w) != nil, "the current default browser is named")
        try await Self.click("setup.notNow", "Not now", in: w, ctx)
      }

      // Welcome: the account's name, Keep in Dock (ticked), Let's go.
      _ = try await ctx.visibleControl("setup.page.welcome", in: w, "Welcome")
      ctx.expectEqual(setup.firstName, "Setup", "the card greets the account's first name")
      _ = try await ctx.visibleControl("setup.memberName", in: w, "the member card's name")
      _ = try await ctx.visibleControl("setup.keepInDock", in: w, "Keep Dew in the Dock")
      ctx.expect(setup.keepInDock, "Keep in Dock is ticked")
      ctx.capture(w, "setup-welcome")
      try await Self.click("setup.primary", "Let's go", in: w, ctx)
      try await ctx.waitUntil("set up: the card gives way to the browser at its frame", timeout: 5) {
        app.onboarding == nil && !controller.showsSignInCard && w.frame == frame && w.styleMask.contains(.resizable)
      }
      ctx.expectEqual(finished, 1, "setup finishes once")
      ctx.expect(setup.store.load().completed, "setup is remembered as done")
      ctx.expectEqual(dock.added, [Bundle.main.bundleURL], "Dew was added to the Dock once")
    }

    s.test("setup: Start fresh shows Pick your apps (six steps); picks become applets, going back and unpicking takes one off",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      try await E2EDew.signIn(ctx, email: "setup-fresh@example.com", name: "Fresh Tester")
      let restore = SetupRestore(app: app)
      let fixture = SetupImportFixture(app: app)
      let dock = RecordingDock()
      let (setup, directory) = try Self.makeSetup(app, fixture: fixture, dock: dock)
      setup.allowsDockChange = false
      ctx.onCleanup {
        app.onboarding = nil
        restore.restore()
        backend.account.logOut()
        try? FileManager.default.removeItem(at: directory)
        await Self.waitForWindowToSettle(w, ctx)
      }
      try await ctx.env.ensureForeground(w)
      app.onboarding = setup
      _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "the browsers page", timeout: 5)
      try await Self.click("setup.startFresh", "Start fresh", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps")
      ctx.expectEqual(setup.model.stepCount, 6, "no import: Pick your apps is on the path, six steps")
      ctx.expectEqual(setup.model.step, 2, "Pick your apps is the second step")
      ctx.expect(fixture.createdWorkspaceIDs.isEmpty, "nothing was imported")
      ctx.capture(w, "setup-apps")
      guard setup.appletPlaces >= 2, app.currentWorkspace?.editableAppletScope != nil else {
        try ctx.skip("this profile's applets are full (or its workspace is private): nothing to pick")
      }
      let before = Set(app.library.applets(for: app.currentWorkspace).map(\.id))
      let active = app.library.activeApplet
      try await Self.click("setup.app.github", "GitHub", in: w, ctx)
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      ctx.expectEqual(setup.pickedApps, ["github", "linear"], "two picks, in order")
      ctx.expectEqual(Array(setup.previewSpec.applets.compactMap { $0 }.suffix(2)), [.asset("github"), .asset("linear")],
                      "the picks land in the preview's applets")
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.look", in: w, "Look")
      @MainActor func added() -> [String] {
        app.library.applets(for: app.currentWorkspace).filter { !before.contains($0.id) }.compactMap { $0.url?.host() }
      }
      ctx.expectEqual(Set(added()), ["github.com", "linear.app"], "the picks became applets")
      ctx.expect(app.library.activeApplet === active, "they weren't opened")
      try await Self.click("setup.back", "Back", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.apps", in: w, "Pick your apps again")
      try await Self.click("setup.app.linear", "Linear", in: w, ctx)
      try await Self.click("setup.primary", "Continue", in: w, ctx)
      _ = try await ctx.visibleControl("setup.page.look", in: w, "Look again")
      ctx.expectEqual(added(), ["github.com"], "unpicking Linear took its applet off; GitHub stays")
      setup.model.complete()
      try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
    }

    s.test("setup: a kind that doesn't come over says why; Try again brings it", requires: [.shellDriver]) { ctx in
      let app = try ctx.unwrap(E2EDew.app, "app")
      let restore = SetupRestore(app: app)
      let fixture = SetupImportFixture(app: app)
      fixture.step = 0.05
      fixture.failing = [.passwords: "Your Mac’s password wasn’t given, so passwords stayed in Arc."]
      let (setup, directory) = try Self.makeSetup(app, fixture: fixture, dock: RecordingDock())
      ctx.onCleanup {
        fixture.undo()
        restore.restore()
        try? FileManager.default.removeItem(at: directory)
      }
      await setup.loadSources()
      await setup.showWhatComesOver()
      if !setup.selectedKinds.contains(.passwords) { setup.toggle(.passwords) }
      setup.bringItOver()
      try await ctx.waitUntil("done", timeout: 5) { setup.model.importStage == .done }
      ctx.expect(setup.result?.failed[.passwords] != nil && setup.result?.landed.contains(.sidebar) == true, "the sidebar landed, passwords didn't")
      ctx.expect(setup.importProblem?.contains("password") == true, "the page says why", setup.importProblem ?? "nil")
      let workspaces = fixture.createdWorkspaceIDs.count
      ctx.expect(workspaces >= 3, "Arc's spaces became workspaces", "\(workspaces)")
      fixture.failing = [:]
      setup.retryFailed()
      try await ctx.waitUntil("passwords came over on a retry", timeout: 5) {
        setup.model.importStage == .done && setup.result?.landed.contains(.passwords) == true
      }
      ctx.expect(setup.result?.failed.isEmpty == true && setup.importProblem == nil, "nothing left out")
      ctx.expectEqual(fixture.createdWorkspaceIDs.count, workspaces, "the sidebar landed once, not again on the retry")
    }
  }
}
