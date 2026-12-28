import AppKit
import DewCore

/// An extension's sign-in that only works in Google Chrome is told by a toast, as the extension's button otherwise looks
/// dead (`ChromeOnlySignInWatch`). It stays until it's closed: the person may be looking for a sign-in window elsewhere.
extension ExtensionsSystem {
  /// The toast's words, all of them. Chromium refuses the call before Google is asked, so they never say Google did.
  enum ChromeOnlySignInWords {
    static let title = "Sign-in failed"
    static func text(_ name: String) -> String { "\(name) uses a sign-in Google only allows in Chrome." }
  }

  static func chromeOnlySignInToastID(_ id: String) -> String { "extension.chromeOnlySignIn.\(id)" }

  func makeChromeOnlySignInWatch() -> ChromeOnlySignInWatch {
    ChromeOnlySignInWatch(scheduler: ClockScheduler(), read: { [weak self] id, done in
      guard let page = self?.chromiumPageForCounts(id) else { return done(nil) }
      Task { @MainActor in done(await Self.chromeSignInRefusals(page)) }
    }, show: { [weak self] id in
      guard let self, let info = self.model.info(id) else { return }
      self.postOneToast?(Toast(id: Self.chromeOnlySignInToastID(id), title: ChromeOnlySignInWords.title,
                               text: ChromeOnlySignInWords.text(info.name), icon: "exclamationmark.triangle.fill",
                               iconColorRole: .failure, sticky: true))
    }, hide: { [weak self] id in self?.dismissToast?(Self.chromeOnlySignInToastID(id)) })
  }

  /// The person is about to use the extension (`ChromeOnlySignInWatch.used`). Nothing is read for one that can't ask for
  /// this sign-in, or on a private page, where Chrome has none either.
  func personUses(_ id: String) {
    guard chromeSignInUsers[id]?.uses == true, let page = activeBrowser(), !page.profile.isIncognito else { return }
    chromeOnlySignIns.used(id)
  }

  /// Which extensions can ask for it, from their manifests: read once per version, off the main thread, as the list
  /// changes, so a click never waits for it.
  func findChromeSignInUsers() {
    let installed = model.installed
    chromeOnlySignIns.keep(Set(installed.lazy.filter(\.isEnabled).map(\.id)))
    chromeSignInUsers = chromeSignInUsers.filter { known in installed.contains { $0.id == known.key && $0.version == known.value.version } }
    for info in installed where chromeSignInUsers[info.id] == nil && info.apiPermissions.contains("identity") {
      guard let folder = controller.installedFolder(of: info.id) else { continue }
      chromeSignInUsers[info.id] = (info.version, false)
      Task { [weak self] in
        let uses = await Task.detached(priority: .utility) {
          (try? Data(contentsOf: folder.appendingPathComponent("manifest.json"))).map(ChromeOnlySignInWatch.usesChromeSignIn) ?? false
        }.value
        guard let self, self.chromeSignInUsers[info.id]?.version == info.version else { return }
        self.chromeSignInUsers[info.id] = (info.version, uses)
      }
    }
  }

  /// Clicks and keys in an extension's popup or side panel are the person using it, heard before its page has them. Only
  /// while one that can ask for this sign-in shows.
  func watchExtensionPageInput() {
    let wanted = [popup?.extensionID, sidePanels.shown?.extensionID].contains { $0.flatMap { chromeSignInUsers[$0]?.uses } == true }
    if !wanted {
      if let monitor = extensionPageInput { NSEvent.removeMonitor(monitor) }
      extensionPageInput = nil
    } else if extensionPageInput == nil {
      // Pointer action: none — only notes that the person used the extension; its page takes the click
      extensionPageInput = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
        self?.heardInput(event)
        return event
      }
    }
  }

  private func heardInput(_ event: NSEvent) {
    guard let window = event.window else { return }
    for (id, handle) in [(popup?.extensionID, popup?.handle), (sidePanels.shown?.extensionID, sidePanels.shown?.handle)] {
      guard let id, let view = handle?.view, view.window === window else { continue }
      let inside = event.type == .keyDown
        ? (window.firstResponder as? NSView)?.isDescendant(of: view) == true
        : view.bounds.contains(view.convert(event.locationInWindow, from: nil))
      if inside { return personUses(id) }
    }
  }

  /// A page Chromium runs, to ask it for a count: the counts are the whole engine's, so any will do. The page in front;
  /// for a WebKit page its stand-in, or the popup or side panel over it.
  private func chromiumPageForCounts(_ id: String) -> (any BrowserHandle)? {
    guard let page = activeBrowser() else { return nil }
    guard #available(macOS 15.4, *), page is WebKitBrowserHandle else { return page }
    return WebKitExtensionBridge.shared.chromiumTab(for: page, extension: id) ?? popup?.handle ?? sidePanels.shown?.handle
  }

  private static func chromeSignInRefusals(_ page: any BrowserHandle) async -> Int? {
    do {
      let answer = try await page.devToolsMethod("Browser.getHistogram", params: ["name": ChromeOnlySignInWatch.histogram])
      return ChromeOnlySignInWatch.refusals(inHistogram: answer)
    } catch {
      // Chromium has no such count until the first call.
      return "\(error)".contains("Cannot find histogram") ? 0 : nil
    }
  }
}
