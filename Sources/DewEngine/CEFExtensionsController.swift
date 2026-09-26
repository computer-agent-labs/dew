import AppKit
import DewCore

/// Extension management for the shared profile (Chrome's own extension system).
@MainActor
final class CEFExtensionsController: ExtensionsController {
  private weak var engine: CEFBrowserEngine?
  private(set) var installed: [ExtensionInfo] = []
  var onChange: (@MainActor () -> Void)?
  var onInstallRequest: (@MainActor (any ExtensionInstallRequest) -> Void)?

  init(engine: CEFBrowserEngine) {
    self.engine = engine
    // Warm up the management page off the launch path; publishes the installed list via onChange.
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      self?.engine?.core.warmUpExtensions()
    }
  }

  var webStoreURL: URL { URL(string: "https://chromewebstore.google.com/category/extensions")! }

  func coreDidChange() {
    guard let core = engine?.core else { return }
    installed = core.installedExtensions.map(Self.info)
    onChange?()
  }

  func deliverInstallRequest(_ request: DewExtensionInstallRequest) {
    if let onInstallRequest {
      onInstallRequest(CEFExtensionInstallRequest(core: request))
    } else {
      // Engine default: Chrome's own install dialog decides.
      request.respondInstall(true)
    }
  }

  static func info(_ e: DewExtensionInfo) -> ExtensionInfo {
    ExtensionInfo(id: e.identifier, name: e.name, version: e.version, description: e.extensionDescription, isEnabled: e.enabled,
                  iconPNG: e.iconPNG, hasPopup: e.hasPopup, optionsURL: e.optionsURL, homepageURL: e.homepageURL,
                  isUnpacked: e.unpacked, permissions: e.permissions)
  }

  func refresh() async {
    guard let core = engine?.core else { return }
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in core.refreshExtensions { c.resume() } }
    installed = core.installedExtensions.map(Self.info)
  }

  func setEnabled(_ id: String, enabled: Bool) async throws {
    guard let core = engine?.core else { throw EngineError.failed("engine gone") }
    let error: String? = await withCheckedContinuation { c in core.setExtension(id, enabled: enabled) { c.resume(returning: $0) } }
    if let error { throw EngineError.failed(error) }
    await refresh()
    onChange?()
  }

  func uninstall(_ id: String) async throws {
    guard let core = engine?.core else { throw EngineError.failed("engine gone") }
    let error: String? = await withCheckedContinuation { c in core.uninstallExtension(id) { c.resume(returning: $0) } }
    if let error { throw EngineError.failed(error) }
    await refresh()
    onChange?()
  }

  func loadUnpacked(at url: URL) async throws -> String {
    guard let core = engine?.core else { throw EngineError.failed("engine gone") }
    let (id, error): (String?, String?) = await withCheckedContinuation { c in
      core.loadUnpackedExtension(atPath: url.path) { i, e in c.resume(returning: (i, e)) }
    }
    guard let id else { throw EngineError.failed(error ?? "load failed") }
    await refresh()
    onChange?()
    return id
  }

  func actionState(_ id: String, for tab: any BrowserHandle) -> ExtensionActionState? {
    guard let core = engine?.core, let h = tab as? CEFBrowserHandle, let s = core.actionState(forExtension: id, tab: h.core) else { return nil }
    return ExtensionActionState(title: s.title, iconPNG: s.iconPNG, badgeText: s.badgeText,
                                badgeBackground: s.badgeBackground.flatMap(CEFBrowserHandle.rgba), hasPopup: s.hasPopup, isEnabled: s.enabled)
  }

  func openAction(_ id: String, for tab: any BrowserHandle, presentation: ExtensionPopupPresentation) async throws -> (any BrowserHandle)? {
    switch presentation {
    case .native:
      // CDP Extensions.triggerAction crashes the browser process in this configuration.
      throw EngineError.unsupported("native action popups are disabled (triggerAction crashes Chromium here); use .hosted")
    case .hosted:
      guard let engine, let h = tab as? CEFBrowserHandle else { throw EngineError.failed("engine gone") }
      let (popup, error): (DewBrowser?, String?) = await withCheckedContinuation { c in
        engine.core.openHostedExtensionPopup(id, forTab: h.core) { p, e in c.resume(returning: (p, e)) }
      }
      guard let popup else { throw EngineError.failed(error ?? "popup failed") }
      return engine.handle(for: popup)
    }
  }
}
