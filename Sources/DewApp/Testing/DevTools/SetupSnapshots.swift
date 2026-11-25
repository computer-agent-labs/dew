import AppKit
import DewCore
import SwiftUI

/// `--ui-scenario=setup` and `setupapps` (each on a fresh profile): every page of the setup in the card, in light and
/// dark, named by the setup's step (`S2-import-light.png` …): the Arc path from the browsers to the welcome card (Look
/// with Personal's picker too), and
/// Pick your apps after a Chrome import. The import is the app's own (`ImportSystem`), reading `SetupFixtureHome`
/// instead of the Mac's browsers. The theme stays Magic; the Mac's appearance changes for each pair.
@MainActor
enum SetupSnapshots {
  /// The fixture home and what the importer had before (put back by `undo`).
  private static var restore: (() -> Void)?

  /// A setup on a throwaway state folder, the app's importer reading `SetupFixtureHome` (Arc and Chrome, with a scripted
  /// Keychain), nothing of the Mac touched.
  static func makeSystem(app: AppState, ardia: Bool = false, dia: Bool = false) -> OnboardingSystem? {
    guard let commands = app.commandSystem, let importer = (NSApp.delegate as? AppDelegate)?.importer else { return nil }
    if restore == nil, let home = try? SetupFixtureHome.make() {
      if ardia { try? SetupFixtureHome.addArdia(to: home) }
      if dia { try? SetupFixtureHome.addDia(to: home) }
      let locator = importer.locator, keys = importer.keyProvider
      importer.locator = BrowserImportLocator(homeDirectory: home)
      importer.keyProvider = E2EScriptedKeychain(answers: Array(repeating: FixtureChromeHome.safeStoragePassword, count: 8))
      importer.webStore = E2EScriptedWebStore() // its extension "installs" with nothing fetched
      restore = {
        importer.locator = locator
        importer.keyProvider = keys
        importer.webStore = nil
        try? FileManager.default.removeItem(at: home)
      }
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-snapshot-\(UUID().uuidString)")
    let system = OnboardingSystem(commands: commands, importer: importer, userDataDirectory: directory)
    system.attach(to: app)
    system.allowsDefaultBrowserChange = false
    system.allowsDockChange = false
    system.dock = NoDock()
    system.memberCardFollowsPointer = false
    // A user id that draws Nibbles, the raccoon with a cookie, on a starry night in the ticket (`MemberMascotTests`).
    system.accountForSnapshots = ("Ada", DateComponents(calendar: .current, year: 2026, month: 10, day: 1).date, "snapshot-member-177")
    system.defaultBrowserForSnapshots = SetupImport.appURL(.arc, in: importer)
    system.refreshDefaultBrowser()
    return system
  }

  /// `browser` picked and counted.
  private static func pick(_ browser: ImportBrowser, in system: OnboardingSystem) async {
    await until { !system.sources.isEmpty }
    system.chooseSource(browser)
    await until { system.importFlow?.scanning == false && system.importFlow?.scan != nil }
  }

  /// The Arc path, from the browsers to the welcome card.
  static func run(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.arc, in: system)
      await shot("S2-import", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what", window)
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      await shot("S2b-import-done", window)
      system.leaveImport()
      await shot("S4-look", window)
      // Personal: the picker in the column (its first colour, then a gradient), then the tiles with Personal picked.
      let oldTheme = system.customTheme
      system.customTheme = .default
      system.editCustomTheme()
      await shot("S4b-look-custom", window)
      system.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
      await shot("S4c-look-custom-gradient", window)
      system.closeCustomTheme()
      await shot("S4d-look-custom-picked", window)
      system.customTheme = oldTheme
      system.colorScheme = .magic
      await system.model.next()
      await shot("S4e-app-icon", window)
      await system.model.next()
      await shot("S5-personalize", window)
      await system.model.next()
      await shot("S6-default", window)
      // Straight to Welcome: the steps before it include Browse in peace, so one more step doesn't reach it.
      system.model.go(to: .welcome)
      await shot("S7-welcome", window)
      #if DEBUG
      // The card as the pointer leaves it at the top-right corner of its side.
      system.memberCardTiltForSnapshots = CGPoint(x: 1, y: -1)
      await shot("S7-welcome-tilt", window)
      system.memberCardTiltForSnapshots = nil
      // A name that takes two lines, under the window.
      system.memberNameForSnapshots = "Alexandria Montgomery"
      await shot("S7-welcome-longname", window)
      system.memberNameForSnapshots = nil
      // The other window shape: Nibbles in the arch, over the aurora.
      let account = system.accountForSnapshots
      system.accountForSnapshots = account.map { ($0.name, $0.memberSince, "snapshot-member-1469") }
      // The account isn't observed; the name is, so setting it redraws the card with the new look.
      system.memberNameForSnapshots = account?.name
      await shot("S7-welcome-arch", window)
      system.accountForSnapshots = account
      system.memberNameForSnapshots = nil
      // Every member-card mascot as the app draws it, with its words, light and dark.
      for dark in [false, true] { MascotSheet.write(dark: dark) }
      #endif
    }
  }

  /// Ardia picked (`setupardia`): what it brings and what comes over, from `SetupFixtureHome.addArdia`.
  static func runArdia(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app, ardia: true) else { return }
      app.onboarding = system
      await pick(.ardia, in: system)
      await shot("S2-import-ardia", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what-ardia", window)
    }
  }

  /// Dia picked (`setupdia`): what it brings, what comes over and what came after Bring it over, from
  /// `SetupFixtureHome.addDia` (its tabs.db is read with the scripted Keychain's answer).
  static func runDia(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app, dia: true) else { return }
      app.onboarding = system
      await pick(.dia, in: system)
      await shot("S2-import-dia", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what-dia", window)
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      await shot("S2b-import-came-dia", window)
    }
  }

  /// Pick your apps after a Chrome import (no favorites to bring), four picked. Its own launch: the import is a
  /// fresh profile's first.
  static func runApps(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.chrome, in: system)
      await system.showWhatComesOver()
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      system.leaveImport()
      for id in ["gmail", "google calendar", "slack", "spotify"] { system.togglePick(id) }
      await shot("S3-apps", window)
    }
  }

  /// Chrome multi-profile import (`setupprofiles`): 2, 4, and 8 profiles (top and scrolled to end) plus What comes over
  /// for 4 profiles, light and dark, on a fresh profile.
  static func runProfiles(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.chrome, in: system)
      guard let flow = system.importFlow else { return }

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

      applyProfiles(twoProfiles)
      await system.showWhatComesOver()
      await shot("S2c-profiles-2", window)

      applyProfiles(fourProfiles)
      await shot("S2c-profiles-4", window)

      system.continueFromProfiles()
      await shot("S2c-profiles-what", window)

      system.goBack()
      applyProfiles(eightProfiles)
      try? await Task.sleep(for: .milliseconds(400))
      await shot("S2c-profiles-8", window)

      // Scroll all the way to the end of the 8-profile list and let `.viewAligned` settle.
      try? await Task.sleep(for: .milliseconds(300))
      let point = NSPoint(x: 189, y: 301)
      for _ in 0..<6 {
        for step in 0..<8 {
          let phase: NSEvent.Phase = step == 0 ? .began : (step == 7 ? .ended : .changed)
          WindowInput.scroll(dy: -60, at: point, in: window, phase: phase)
          try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(250))
      }
      try? await Task.sleep(for: .milliseconds(800))
      await shot("S2c-profiles-8-scrolled", window)
    }
  }

  /// macOS 27's Authorize step for Chrome (light): the real folder panel and its guide strip over Setup's "What comes
  /// over" (`setupchromeauthorize`) or the import window (`importchromeauthorize`), then the card that says the
  /// panel was closed. The fixture's Chrome folder stands in for the kept one (locked until the panel is up); the
  /// panel never authorizes. `<name>-panel.png`: the screen under the window, the panel and its strip (the panel's own
  /// drawing is the panel service's, so a capture of Dew's windows gets it blank; this needs Screen Recording and a
  /// shown desktop: a foreground run). `<name>.png` (the scenario's own capture): the card after it's closed.
  static func runChromeAuthorize(app: AppState, window: NSWindow, inSetup: Bool, name: String) async {
    guard let importer = (NSApp.delegate as? AppDelegate)?.importer else { return }
    NSApp.appearance = NSAppearance(named: .aqua)
    let system = inSetup ? makeSystem(app: app) : nil
    if !inSetup, restore == nil, let home = try? FixtureChromeHome.make() {
      let locator = importer.locator
      importer.locator = BrowserImportLocator(homeDirectory: home)
      restore = {
        importer.locator = locator
        try? FileManager.default.removeItem(at: home)
      }
    }
    let protects = ImportBrowser.macOSProtectsBrowserData, authorize = importer.authorizeFolder
    let chrome = importer.locator.dataDirectory(for: .chrome)
    ImportBrowser.macOSProtectsBrowserData = true
    importer.treatsFixtureHomeAsProtected = true
    try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
    importer.authorizeFolder = { folder, prompt in
      // Readable again for the panel's own listing; closed below without Authorize.
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
      return await ImportFolderPanel.authorize(folder, prompt: prompt)
    }
    defer {
      ImportFolderPanel.cancel()
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
      ImportBrowser.macOSProtectsBrowserData = protects
      importer.treatsFixtureHomeAsProtected = false
      importer.authorizeFolder = authorize
      NSApp.appearance = nil
    }
    let flow: ImportFlow?
    if let system {
      app.onboarding = system
      await until { !system.sources.isEmpty }
      system.chooseSource(.chrome)
      await system.showWhatComesOver()
      system.importFlow?.selectedTypes.subtract([.passwords, .cookies])
      try? await Task.sleep(for: .milliseconds(800))
      system.bringItOver()
      flow = system.importFlow
    } else {
      importer.presentImport(browser: .chrome)
      try? await Task.sleep(for: .milliseconds(800))
      flow = importer.currentFlow
      flow?.selectedTypes = [.history, .bookmarks]
      if let flow { importer.startImport(flow) }
    }
    await until { NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible } }
    try? await Task.sleep(for: .milliseconds(1500))
    if let panel = NSApp.windows.first(where: { $0 is NSOpenPanel && $0.isVisible }) {
      let area = ([window, panel] + (panel.childWindows ?? [])).map(\.frame).reduce(NSRect.null) { $0.union($1) }
      WindowSnapshot.writeScreen(area.insetBy(dx: -24, dy: -24), to: UIScenarios.snapshotDir.appendingPathComponent("\(name)-panel.png"))
    }
    ImportFolderPanel.cancel()
    await until { flow?.problem != nil }
    try? await Task.sleep(for: .milliseconds(800))
  }

  /// The import window waiting for the Files & Folders switch, its step in the browser card's lower part:
  /// `<name>-chrome.png` and `<name>-edge.png` in light (each in its browser's tint), `<name>-chrome-dark.png`.
  static func runImportWaiting(app: AppState, window: NSWindow, name: String) async {
    guard let importer = (NSApp.delegate as? AppDelegate)?.importer else { return }
    if restore == nil, let home = try? FixtureChromeHome.make() {
      // Edge reads the same Chromium profile.
      try? FileManager.default.copyItem(at: home.appendingPathComponent("Library/Application Support/Google/Chrome"),
                                        to: home.appendingPathComponent("Library/Application Support/Microsoft Edge"))
      let locator = importer.locator
      importer.locator = BrowserImportLocator(homeDirectory: home)
      restore = {
        importer.locator = locator
        try? FileManager.default.removeItem(at: home)
      }
    }
    defer { NSApp.appearance = nil }
    for (browser, appearance, suffix) in [(ImportBrowser.chrome, NSAppearance.Name.aqua, "chrome"), (.edge, .aqua, "edge"),
                                          (.chrome, .darkAqua, "chrome-dark")] {
      NSApp.appearance = NSAppearance(named: appearance)
      importer.dismiss()
      try? await Task.sleep(for: .milliseconds(500))
      importer.presentImport(browser: browser)
      await until { importer.currentFlow?.stage == .confirm && importer.currentFlow?.browser == browser }
      try? await Task.sleep(for: .milliseconds(1200))
      guard let flow = importer.currentFlow else { continue }
      flow.selectedTypes = [.history, .bookmarks]
      flow.access = .waitingForBrowserData
      try? await Task.sleep(for: .milliseconds(1100))
      WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("\(name)-\(suffix).png"))
    }
  }

  private static func withMagic(_ app: AppState, _ body: () async -> Void) async {
    let oldScheme = app.preferences.colorScheme
    app.colorScheme = .magic
    await body()
    app.colorScheme = oldScheme
  }

  /// The window in light, then in dark (the Mac's appearance; the theme stays Magic).
  private static func shot(_ name: String, _ window: NSWindow) async {
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      NSApp.appearance = NSAppearance(named: appearance)
      try? await Task.sleep(for: .milliseconds(1100))
      WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("\(name)-\(suffix).png"))
    }
    NSApp.appearance = nil
  }

  private static func until(seconds: Int = 6, _ condition: () -> Bool) async {
    for _ in 0..<(seconds * 10) where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// Puts the importer back (a snapshot run's profile is thrown away with what came in).
  static func undo() {
    restore?()
    restore = nil
  }

  /// A Dock without Dew, that's never changed.
  struct NoDock: SetupDock {
    func contains(_ appURL: URL, bundleID: String?) -> Bool { false }
    func add(_ appURL: URL, bundleID: String?) -> Bool { false }
  }
}

#if DEBUG
/// Snapshots: all 162 member-card mascots (`MemberMascot.all`, numbered in order) in their windows with their pet-name
/// stickers, as the card draws them, one sheet per window shape (`mascots-<arch|ticket>-<light|dark>.png`). Mascot i
/// stands in its kind's landscape pool[i % pool.count], so every landscape shows in both shapes and no space thing is
/// on a daytime one: the fit check for the art.
private struct MascotSheet: View {
  let dark: Bool
  let window: MemberWindow

  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(134), spacing: 10), count: 12), spacing: 12) {
      ForEach(Array(MemberMascot.all.enumerated()), id: \.offset) { index, mascot in
        let pool = MemberLandscape.pool(space: MemberMascot.isSpace(mascot.key))
        VStack(spacing: 2) {
          MemberWindowSample(look: MemberLook(mascot: mascot.key, landscape: pool[index % pool.count], window: window))
            .scaleEffect(0.6, anchor: .topLeading)
            .frame(width: 130, height: 131, alignment: .topLeading)
          Text(verbatim: "\(index + 1). \(mascot.name)")
            .font(.system(size: 10, weight: .medium)).lineLimit(1)
            .frame(width: 134, alignment: .center)
        }
      }
    }
    .padding(16)
    .foregroundStyle(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.75))
    .background(Swatch.peachCarbon.opacity(dark ? 0.9 : 1))
    .background(dark ? Color.black : Color.white)
    .environment(\.colorScheme, dark ? .dark : .light)
  }

  @MainActor static func write(dark: Bool) {
    for window in MemberWindow.allCases {
      let renderer = ImageRenderer(content: MascotSheet(dark: dark, window: window))
      renderer.scale = 2
      guard let cg = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
      try? data.write(to: UIScenarios.snapshotDir.appendingPathComponent("mascots-\(window.rawValue)-\(dark ? "dark" : "light").png"))
    }
  }
}
#endif
