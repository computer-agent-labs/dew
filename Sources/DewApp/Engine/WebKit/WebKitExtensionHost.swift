import AppKit
import DewCore
import WebKit

/// One extension a Chromium profile has on, as WebKit pages of that profile load it (`WebKitExtensionHost.sync`).
struct WebKitExtensionSource: Equatable, Sendable {
  var id: String
  var version: String
  var folder: URL
  var grants: Grants
  /// Allowed in incognito (and on there) in its Chromium profile: its copy runs on that profile's private pages only then.
  var incognito: Bool

  enum Grants: Equatable, Sendable {
    /// What Chromium granted it in this profile (`chrome.management`'s permissions and hosts, its content scripts'
    /// matches with them).
    case chromium(permissions: [String], hosts: [String])
    /// What a new install grants (its manifest's required permissions and hosts): a separate profile's copy, whose own
    /// grants Chromium's listing doesn't give.
    case atInstall
    /// Chromium couldn't say: nothing granted until it can.
    case unknown
  }

  /// Loaded again (unloaded, then loaded) when this changes; grants and incognito change in place.
  var loadKey: String { "\(version)|\(folder.path)" }
}

/// Chromium's extensions on WebKit pages (macOS 15.4+, an engine with patch 0077): the page side of one extension,
/// Chromium's (`WebKitExtensionBridge`), in WebKit's own extension engine (`WKWebExtensionController`), with nothing of
/// WebKit changed: one host per Chromium profile (`WebKitBrowserEngine.extensionHost(for:)`), whose pages and private
/// pages run the content scripts and static rules of the extensions that profile has on.
///
/// Each extension loads from a clone of the folder Chromium runs it from (`WebKitExtensionClone`: no background, Dew's
/// shim first), under its Chrome id (its pages' `webkit-extension://<id>/`), with exactly what Chromium granted it.
/// Everything else (its worker, storage, popup, toolbar, windows and pages it opens, permission requests) is its
/// Chromium copy's, whose tabs and windows the extension sees; WebKit is told of no tab or window. WebKit's storage folder
/// holds only what WebKit keeps for the clone (its compiled rules).
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionHost: NSObject {
  /// One extension's state here (the E2E, logs).
  struct Status: Equatable {
    var id: String
    var name: String
    var loaded: Bool
    var problems: [String]
  }

  let controller: WKWebExtensionController
  /// The Chromium profile whose extensions these are.
  let profile: ProfileKind
  private var loaded: [String: (source: WebKitExtensionSource, context: WKWebExtensionContext, clone: URL)] = [:]
  /// Clones being loaded (`apply`): in use, though not loaded yet.
  private var loading: Set<URL> = []
  /// Why each extension that didn't load didn't (WebKit's error), by id.
  private(set) var failures: [String: String] = [:]
  /// The pages made with this host's controller (its private pages too), in the order they opened, each with what
  /// follows its title and same-document address (its stand-in follows; a new document is `didCommit`).
  private var pageEntries: [(page: WeakPage, watch: [NSKeyValueObservation])] = []
  /// The sync under way: the next waits for it (one extension is never loaded twice).
  private var syncing: Task<Void, Never>?
  /// The first sync has finished: a page made before it waits for it, up to a cap, before its first load
  /// (`WebKitBrowserEngine.makePage`), so its first document runs the content scripts.
  private(set) var hasSynced = false
  /// The first load of the profile's extensions (reading Chromium's list, then `sync`), made with the host: what a first
  /// page waits for, from the start.
  var firstLoad: Task<Void, Never>?

  final class WeakPage {
    weak var page: WebKitBrowserHandle?
    init(_ page: WebKitBrowserHandle) { self.page = page }
  }

  /// Where its clones are made (`WebKitExtensionClone.root`).
  let cloneRoot: URL

  /// `identifier`: WebKit's storage for the clones (`WKWebExtensionController.Configuration`); `store`: the website data
  /// their requests use (the profile's); `cloneRoot`: the clones' folder.
  init(profile: ProfileKind, identifier: UUID, store: WKWebsiteDataStore, cloneRoot: URL) {
    let configuration = WKWebExtensionController.Configuration(identifier: identifier)
    configuration.defaultWebsiteDataStore = store
    controller = WKWebExtensionController(configuration: configuration)
    self.profile = profile
    self.cloneRoot = cloneRoot
    super.init()
  }

  // MARK: Extensions

  /// Loads what `sources` has that isn't loaded here (or moved to another version or folder), applies changed grants and
  /// incognito in place, and unloads what it no longer has. `installed`: Chromium's installed extensions: one unloaded
  /// that isn't among them was uninstalled, and its WebKit data goes too (as Chromium's does).
  func sync(_ sources: [WebKitExtensionSource], installed: Set<String>? = nil) async {
    let previous = syncing
    let task = Task { @MainActor [weak self] in
      await previous?.value
      await self?.apply(sources, installed: installed)
      self?.hasSynced = true
    }
    syncing = task
    await task.value
  }

  /// Waits for the first load (`firstLoad`), at most `cap` (a page's first load waits for it).
  func firstSync(cap: Duration) async {
    guard !hasSynced, let first = firstLoad else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await first.value }
      group.addTask { try? await Task.sleep(for: cap) }
      await group.next()
      group.cancelAll()
    }
  }

  private func apply(_ sources: [WebKitExtensionSource], installed: Set<String>?) async {
    // Removals from the last sync end first: an extension installed again loads onto no leftover.
    let pending = removals
    removals = []
    for removal in pending { await removal.value }
    var wanted: [String: WebKitExtensionSource] = [:]
    for source in sources where wanted[source.id] == nil { wanted[source.id] = source }
    let bridge = WebKitExtensionBridge.shared
    var uninstalled = Set<String>()
    for (id, entry) in loaded where wanted[id]?.loadKey != entry.source.loadKey {
      try? controller.unload(entry.context)
      loaded[id] = nil
      bridge.extensionUnloaded(id, on: pages)
      if wanted[id] == nil, let installed, !installed.contains(id) { uninstalled.insert(id) }
    }
    if !uninstalled.isEmpty { removeData(of: uninstalled) }
    // The first sync with Chromium's list: what was uninstalled while no host of this profile was there (no WebKit page
    // of it this run) goes now.
    if !hasSynced, let installed { removeData(notIn: installed) }
    failures = failures.filter { wanted[$0.key] != nil }
    var allowedInPrivate: [String] = []
    for source in wanted.values {
      if let entry = loaded[source.id] {
        if entry.source.grants != source.grants { Self.grant(source.grants, to: entry.context) }
        if entry.source.incognito != source.incognito {
          entry.context.hasAccessToPrivateData = source.incognito
          if source.incognito {
            allowedInPrivate.append(source.id)
          } else {
            bridge.withdraw(source.id, from: pages.filter(\.profile.isIncognito))
          }
        }
        loaded[source.id]?.source = source
        continue
      }
      // One extension, Chromium's: WebKit runs only its page side, from a clone of its folder (no background, Dew's shim
      // first); an extension the bridge can't serve isn't on WebKit pages.
      if WebKitExtensionBridge.notOnWebKitPages.contains(source.id) { continue }
      let folder: URL
      do {
        folder = try WebKitExtensionClone.make(from: source.folder, id: source.id, version: source.version, root: cloneRoot)
      } catch {
        failures[source.id] = String(describing: error)
        continue
      }
      loading.insert(folder)
      defer { loading.remove(folder) }
      do {
        let webExtension = try await WKWebExtension(resourceBaseURL: folder)
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = source.id
        if let base = URL(string: "webkit-extension://\(source.id)/") { context.baseURL = base }
        context.isInspectable = true
        // Private pages only when Chromium has it allowed in incognito in this profile.
        context.hasAccessToPrivateData = source.incognito
        Self.grant(source.grants, to: context)
        try controller.load(context)
        loaded[source.id] = (source, context, folder)
        failures[source.id] = nil
        bridge.extensionLoaded(source.id, folder: folder)
      } catch {
        failures[source.id] = String(describing: error)
      }
    }
    // Each page runs what applies to it now (an extension loaded while it was open gets it a stand-in); a private page
    // whose click asked for one now allowed there loads again.
    for page in pages { bridge.serve(page, extensions: applicable(to: page)) }
    for id in allowedInPrivate { bridge.accessGranted(id, on: pages) }
  }

  /// What Chromium granted, granted here; everything else the extension lists (its required and optional permissions and
  /// hosts) back to not decided (`unknown`: WebKit takes only explicit statuses). A grant Chromium dropped goes from here
  /// too.
  static func grant(_ grants: WebKitExtensionSource.Grants, to context: WKWebExtensionContext) {
    let webExtension = context.webExtension
    let permissions = webExtension.requestedPermissions.union(webExtension.optionalPermissions)
    let patterns = webExtension.allRequestedMatchPatterns.union(webExtension.optionalPermissionMatchPatterns)
    let grantedPermissions: Set<String>, grantedPatterns: [WKWebExtension.MatchPattern]
    switch grants {
    case .chromium(let apis, let hosts):
      grantedPermissions = Set(apis)
      grantedPatterns = hosts.compactMap { try? WKWebExtension.MatchPattern(string: $0) }
    case .atInstall:
      grantedPermissions = Set(webExtension.requestedPermissions.map(\.rawValue))
      grantedPatterns = Array(webExtension.allRequestedMatchPatterns)
    case .unknown:
      grantedPermissions = []
      grantedPatterns = []
    }
    for permission in permissions {
      context.setPermissionStatus(grantedPermissions.contains(permission.rawValue) ? .grantedExplicitly : .unknown, for: permission)
    }
    let granted = Set(grantedPatterns.map(\.string))
    for pattern in patterns where !granted.contains(pattern.string) { context.setPermissionStatus(.unknown, for: pattern) }
    for pattern in grantedPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
    // Redirect rules (a blocker's stand-in scripts) need declarativeNetRequest and access to the request's host in Chrome;
    // WebKit applies them only with declarativeNetRequestWithHostAccess: given to WebKit's copy with those two.
    let redirects = grantedPermissions.contains(WKWebExtension.Permission.declarativeNetRequest.rawValue) && !grantedPatterns.isEmpty
    if !webExtension.requestedPermissions.union(webExtension.optionalPermissions).contains(.declarativeNetRequestWithHostAccess) {
      context.setPermissionStatus(redirects ? .grantedExplicitly : .unknown, for: .declarativeNetRequestWithHostAccess)
    }
  }

  /// An uninstalled extension's WebKit data (what WebKit kept for its clone: its compiled rules) goes, as Chromium's does:
  /// its folder in the controller's storage, once it's unloaded (WebKit's `removeData` keeps the folder and its record).
  private func removeData(of ids: Set<String>) {
    removals.append(Self.removeStorage(in: storageFolder) { ids.contains($0) })
  }

  /// Folder removals under way: the next sync waits for them, so a reinstall right after an uninstall keeps its new data.
  private var removals: [Task<Void, Never>] = []

  /// The WebKit data of extensions Chromium no longer has (none of them is loaded here).
  private func removeData(notIn installed: Set<String>) {
    let loadedIDs = Set(loaded.keys)
    removals.append(Self.removeStorage(in: storageFolder) { !installed.contains($0) && !loadedIDs.contains($0) })
  }

  /// Every extension's WebKit data here goes (its profile was deleted; call after `unloadAll`).
  func removeAllData() {
    removals.append(Self.removeStorage(in: storageFolder) { _ in true })
  }

  /// The extensions' WebKit data in the storage `identifier` names, without a host (a deleted profile's never opened this
  /// run).
  static func removeAllData(identifier: UUID) {
    _ = removeStorage(in: storageFolder(of: WKWebExtensionController(configuration: .init(identifier: identifier)))) { _ in true }
  }

  /// This controller's storage folder, one folder per extension id (WebKit's `_storageDirectoryPath`; nil where this
  /// WebKit has none: nothing is removed then).
  private var storageFolder: URL? { Self.storageFolder(of: controller) }

  private static func storageFolder(of controller: WKWebExtensionController) -> URL? {
    let configuration = controller.configuration
    guard configuration.responds(to: NSSelectorFromString("_storageDirectoryPath")),
          let path = configuration.value(forKey: "_storageDirectoryPath") as? String, !path.isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  /// Removes the extension folders in `folder` whose id `matches` (extension ids only: 32 letters a–p), off the main thread.
  private static func removeStorage(in folder: URL?, where matches: (String) -> Bool) -> Task<Void, Never> {
    guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return Task {} }
    let gone = names.filter { $0.count == 32 && $0.allSatisfy { ("a"..."p").contains($0) } && matches($0) }
    guard !gone.isEmpty else { return Task {} }
    return Task.detached(priority: .utility) {
      for name in gone { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true)) }
    }
  }

  /// Whether `id` has WebKit data here (the E2E).
  func hasStoredData(_ id: String) -> Bool {
    storageFolder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(id).path) } ?? false
  }

  var statuses: [Status] {
    let ok = loaded.map { id, entry in
      let errors = entry.context.webExtension.errors + entry.context.errors
      var problems: [String] = []
      for error in errors where !problems.contains(error.localizedDescription) { problems.append(error.localizedDescription) }
      return Status(id: id, name: entry.context.webExtension.displayName ?? id, loaded: entry.context.isLoaded, problems: problems)
    }
    let failed = failures.map { Status(id: $0.key, name: $0.key, loaded: false, problems: [$0.value]) }
    return (ok + failed).sorted { $0.id < $1.id }
  }

  func context(for id: String) -> WKWebExtensionContext? { loaded[id]?.context }

  /// Every extension goes (the account closing, its profile's pages all closed or the profile deleted).
  func unloadAll() {
    for entry in loaded.values { try? controller.unload(entry.context) }
    loaded.removeAll()
    failures.removeAll()
  }

  // MARK: Pages

  /// A WebKit page made with this host's controller (a private one too): it runs the extensions that apply to it.
  func pageOpened(_ page: WebKitBrowserHandle) {
    guard !pages.contains(where: { $0 === page }) else { return }
    let view = page.webView
    let changed: @MainActor () -> Void = { [weak page] in
      if let page { WebKitExtensionBridge.shared.pageChanged(page, newDocument: false) }
    }
    pageEntries.append((WeakPage(page), [
      view.observe(\.url) { _, _ in MainActor.assumeIsolated { changed() } },
      view.observe(\.title) { _, _ in MainActor.assumeIsolated { changed() } },
    ]))
    WebKitExtensionBridge.shared.serve(page, extensions: applicable(to: page))
  }

  func pageClosed(_ page: WebKitBrowserHandle) {
    pageEntries.removeAll { $0.page.page == nil || $0.page.page === page }
  }

  /// The live pages made with this host's controller, in the order they opened.
  var pages: [WebKitBrowserHandle] { pageEntries.compactMap(\.page.page) }

  /// The loaded extensions `page` runs: all of them, or on a private page those allowed in incognito.
  func applicable(to page: WebKitBrowserHandle) -> [String] {
    loaded.filter { !page.profile.isIncognito || $0.value.source.incognito }.keys.sorted()
  }

  /// The clone folders this host loads or is loading (`WebKitExtensionClone.prune` keeps them).
  var clonesInUse: Set<URL> { Set(loaded.values.map(\.clone)).union(loading) }
}
