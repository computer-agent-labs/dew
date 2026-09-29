import AppKit
import Observation
import DewCore
import SwiftUI

/// Onboarding without a Dew account: Pick your look → The basics → Bring it all over →
/// Make it the default → done, over a full-bleed wallpaper with a glass panel. No persona / source questions,
/// sign-in or Pro-trial paywall.
///
/// Wiring, after `CommandSystem` / `ExtensionsSystem` / `ImportSystem`:
/// ```
/// let onboarding = OnboardingSystem(commands: commandSystem, importer: importer, userDataDirectory: userDataDir)
/// if onboarding.needsOnboarding {             // false under --e2e / --skip-onboarding or once completed
///   // window: 1000×750 centred, movable by background (Metrics.onboardingWindowMinSize)
///   onboarding.onWillFinish = { grow the window to NSScreen.main!.visibleFrame (animated) }
///   onboarding.onFinished = { hide the onboarding view; show the browser }
///   show `onboarding.view()` full-window (inside the Palette environment, above the browser UI, below the modal layer)
/// }
/// ```
@MainActor
@Observable
final class OnboardingSystem {
  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored weak var importer: ImportSystem?
  @ObservationIgnored let store: OnboardingStateStore
  let model: OnboardingModel
  /// The "Bring it all over" page's flow (inline: no spinner / alerts), pre-selecting the system default browser.
  let importFlow: ImportFlow?

  /// Background photo (old: daily wallpapers from the Dew backend; now the Mac's own desktop pictures).
  private(set) var wallpaper: CGImage?
  private(set) var wallpaperColors: WallpaperColors?
  @ObservationIgnored var wallpaperCandidates: [URL]
  @ObservationIgnored private var wallpaperIndex = 0

  /// Refreshed on the default-browser page.
  private(set) var defaultBrowserName: String?
  private(set) var dewIsDefault = false

  // MARK: Shell hooks

  /// The panel hid (last page): grow the window to the screen's visible frame.
  @ObservationIgnored var onWillFinish: () -> Void = {}
  /// Onboarding completed (persisted): remove the onboarding view.
  @ObservationIgnored var onFinished: () -> Void = {}
  /// Snapshot/test builds: never touch the system default browser.
  @ObservationIgnored var allowsDefaultBrowserChange = true
  /// Snapshots: show the panel at once (no fade-in from black).
  @ObservationIgnored var skipsIntro = false

  var env: CommandEnvironment { commands.env }

  init(commands: CommandSystem, importer: ImportSystem?, userDataDirectory: URL,
       wallpaperCandidates: [URL] = OnboardingSystem.systemWallpapers()) {
    self.commands = commands
    self.importer = importer
    self.store = OnboardingStateStore(userDataDirectory: userDataDirectory)
    self.wallpaperCandidates = wallpaperCandidates
    var pages = OnboardingPage.allCases
    if importer == nil { pages.removeAll { $0 == .migrate } }
    // Already signed in (a profile that was onboarded before, or a session restored): no account page.
    if commands.env.backend?.account.isSignedIn == true { pages.removeAll { $0 == .account } }
    self.model = OnboardingModel(pages: pages)
    if let importer {
      let flow = ImportFlow(presetTypes: nil)
      flow.inline = true
      self.importFlow = flow
      // Old default: logins + history (+ open tabs for Arc, whose spaces are the point).
      if let browser = Self.systemDefaultBrowser().flatMap({ Bundle(url: $0)?.bundleIdentifier }).flatMap(ImportBrowser.forBundleIdentifier),
         importer.hasData(browser) {
        flow.initialTypes = browser == .arc ? [.cookies, .history, .session] : [.cookies, .history]
        importer.select(browser, in: flow)
      } else {
        flow.initialTypes = [.cookies, .history]
      }
    } else {
      self.importFlow = nil
    }
    importFlow?.onFinished = { [weak self] in self?.model.skip() }
    model.canLeave = { [weak self] page in await self?.canLeave(page) ?? true }
    model.onComplete = { [weak self] in self?.finish() }
    refreshDefaultBrowser()
  }

  var needsOnboarding: Bool { store.shouldPresent() }

  func view() -> some View { OnboardingView(system: self) }

  // MARK: Pages

  private func canLeave(_ page: OnboardingPage) async -> Bool {
    switch page {
    case .account:
      // "Sign in" opens the sign-in modal (above the onboarding); the page moves on once signed in.
      guard let backend = env.backend, !backend.account.isSignedIn else { return true }
      env.modals.present(.signIn)
      return false
    case .defaultBrowser: return await makeDewDefault()
    default: return true
    }
  }

  /// Reaching the last page hides the panel; the old flow completed ~2 s later.
  func pageDidChange() {
    if model.page == .defaultBrowser { refreshDefaultBrowser() }
    guard model.isLastPage else { return }
    onWillFinish()
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      self?.model.complete()
    }
  }

  private func finish() {
    store.markCompleted()
    env.context.startWalkthrough()
    onFinished()
  }

  // MARK: Default browser

  static func systemDefaultBrowser() -> URL? { DefaultBrowser.systemDefaultBrowser() }

  func refreshDefaultBrowser() {
    let appURL = Self.systemDefaultBrowser()
    dewIsDefault = appURL.flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    defaultBrowserName = appURL.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
  }

  /// "Make Dew my default": asks macOS to make Dew the http(s) handler (the system shows its confirmation), then
  /// waits up to 6 s for the change like the old flow. Stays on the page when declined.
  private func makeDewDefault() async -> Bool {
    refreshDefaultBrowser()
    if dewIsDefault { return true }
    guard allowsDefaultBrowserChange else { return true }
    _ = await DefaultBrowser.makeDewDefault()
    refreshDefaultBrowser()
    return dewIsDefault
  }

  // MARK: Wallpaper

  /// Full-size pictures in /System/Library/Desktop Pictures (sorted; the first pick follows the day of the year).
  nonisolated static func systemWallpapers() -> [URL] {
    let directory = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
    let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                             options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
    return urls
      .filter { ["heic", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  func loadWallpaper() async {
    guard !wallpaperCandidates.isEmpty else { return }
    if wallpaper == nil {
      let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
      wallpaperIndex = (day - 1) % wallpaperCandidates.count
    }
    let url = wallpaperCandidates[wallpaperIndex]
    let screens = WallpaperCache.screenSizes
    // Display-size decode + one-off software extraction (like the new-page wallpaper): a full-resolution decode and the
    // shared Metal contexts kept hundreds of MB in the main process until quit.
    let loaded = await Task.detached(priority: .userInitiated) { () -> (CGImage, WallpaperColors)? in
      guard let image = WallpaperCache.decodeForScreens(url, screens: screens) else { return nil }
      return (image, KeyColorExtraction.colors(of: image, renderer: .scopedSoftware))
    }.value
    guard let loaded else { return }
    wallpaper = loaded.0
    wallpaperColors = loaded.1
  }

  /// "Shuffle background".
  func shuffleWallpaper() {
    guard !wallpaperCandidates.isEmpty else { return }
    wallpaperIndex = (wallpaperIndex + 1) % wallpaperCandidates.count
    Task { await loadWallpaper() }
  }

  /// Snapshots: a fixed background.
  func setWallpaper(_ image: CGImage?) {
    wallpaper = image
    wallpaperColors = image.map { KeyColorExtraction.colors(of: $0, renderer: .scopedSoftware) }
  }
}
