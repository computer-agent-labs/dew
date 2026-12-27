import AppKit
import CryptoKit
import os
import DewCore
import DewEngine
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
/// shim first), under its Chrome id (its pages' `chrome-extension://<id>/`), with exactly what Chromium granted it.
/// Everything else (its worker, storage, popup, toolbar, windows and pages it opens, permission requests) is its
/// Chromium copy's, whose tabs and windows the extension sees; WebKit is told of no tab or window. WebKit's storage folder
/// holds only what WebKit keeps for the clone (its compiled rules).
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionHost: NSObject {
  nonisolated static let log = Logger(subsystem: "com.dewbrowser.macos", category: "webkit-extensions")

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
  /// The sources of the last sync (a mend loads an extension again from them).
  private var lastSources: [WebKitExtensionSource]?
  /// The extensions whose WebKit rules store was mended since they last loaded (once each).
  private var mended: Set<String> = []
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

  /// Copies of each loaded extension's last compiled rule list, for the new pages WebKit gives none
  /// (`WebKitRuleListCopies`).
  let listCopies: WebKitRuleListCopies
  /// The extensions whose relay is applying a change now (WebKit compiling its rules): from its first rules step to its
  /// answer.
  private(set) var compiling: Set<String> = []
  /// Whether extension `id`'s relay still has work under way (a test's look): a change waiting to be read, a read in
  /// flight, a state sent and not answered yet, or rules compiling. Log lines can go quiet for seconds while WebKit runs
  /// one step, so only this says the last change has landed.
  func relayBusy(_ id: String) -> Bool {
    relayBursts[id] != nil || relayReads[id] != nil || relaySentDynamic[id]?.isEmpty == false || compiling.contains(id)
  }
  /// The extensions Dew just loaded (an install, turned on, a launch), whose rules WebKit compiles as it loads them: until
  /// WebKit's compiled list file changed (15 minutes at most; one that doesn't change was compiled already). An unload
  /// starts no compile.
  private(set) var loadCompiling: Set<String> = []
  /// The extensions installed this run (no compiled list before their load), until whichever comes first: WebKit wrote
  /// their first list, their relay's first apply ended (applied or not), or `firstInstallWindow` passed. Their relay
  /// takes a refused ruleset change for WebKit busy compiling them (and waits it out), not for one it won't take; an
  /// extension whose first compile writes no list (none of its rulesets on, its ruleset changes refused) mustn't keep the
  /// long wait.
  private(set) var firstInstalls: Set<String> = []
  /// The longest an install counts as one: past the first compiles measured (a big blocker's 44 to 92 s on an M2, about
  /// 60 s on a macOS 15 VM).
  static let firstInstallWindow: Duration = .seconds(120)
  /// Whether WebKit is compiling an extension's rules Dew started: new pages then get no extension's list from WebKit.
  var anyCompiling: Bool { !compiling.isEmpty || !loadCompiling.isEmpty }
  /// A site pause each extension sent and WebKit hasn't compiled yet: the sites, whose pages go without its list
  /// meanwhile.
  private(set) var pausing: [String: [String]] = [:]
  /// The sites each extension resumed (a site pause WebKit applied that its state no longer has), until WebKit's compile
  /// of the resume lands: their pages have the extension's list from before the pause meanwhile.
  private(set) var resuming: [String: [String]] = [:]
  /// The sites each extension pauses by a rule Dew applies itself (`heldPauses`): the rule never goes to WebKit (no
  /// compile for a pause or its resume), and Dew keeps the extension's list off the pages whose top is on one of them,
  /// from each navigation there until the page leaves, and again after any compile of the extension (WebKit puts its list
  /// back on every page as one lands). Kept in the clone (`heldPausesFileName`) for the next launch.
  private(set) var heldPauses: [String: [String]] = [:]
  /// The pages each extension's list is off for a held pause (their top on a site it holds).
  private var heldOff: [ObjectIdentifier: Set<String>] = [:]
  /// The held pauses of each extension that went into a compile that ran anyway (`WebKitSitePauses.hold`), by kind
  /// (`dynamic`, `session`): in WebKit's list, so a compile's landing doesn't lift them. Its dynamic ones are kept for the
  /// next launch (`compiledPausesFile`); WebKit keeps no session rules over one.
  private(set) var compiledPauses: [String: [String: Set<String>]] = [:]
  /// The rules last sent to each extension's relay, by kind, hashed: what WebKit has once they apply (a kind sent the same
  /// again compiles nothing). Unknown after a load: the dynamic rules' record then (`appliedFile`), and no session rules.
  private var sentRuleHashes: [String: [String: String]] = [:]
  /// The highest priority of a rule that isn't an allow, in each static ruleset of a clone (by its path and the ruleset's
  /// id): read once a load, when a state first has a pause Dew could hold (`staticTopPriority`).
  private var staticTops: [String: Int] = [:]
  /// The site-wide allow rules (`allowAllRequests`) of the state last sent to each relay, and of the last state it
  /// applied, as sorted JSON (with the sites each pauses): one new against the applied state is a site pause.
  private var sentAllows: [String: [String: [String]]] = [:]
  private var appliedAllows: [String: Set<String>] = [:]
  /// The pauses compiled into an extension's list as it loaded (`compiledPauses`), until WebKit applies a state of its:
  /// only for resumes (its other allow rules are unknown until then, so nothing is a new pause against them).
  private var pausesAtLoad: [String: Set<String>] = [:]
  /// The states sent to each relay and not answered yet, oldest first: each one's number and its allow rules. An answer
  /// drops it and every older one, so only the states still on their way stay.
  private var sentStates: [String: [(seq: Int, allows: Set<String>)]] = [:]
  /// The number the next state sent to a relay gets (sent back with its answer).
  private var nextStateSeq = 1
  /// What happened to the copies, in order (a test's look): copies made, given, lists taken off for a pause.
  private(set) var copyLog: [String] = []

  /// How many lines `relayConnects`, `relayWakes` and `copyLog` keep each, the newest: 1,000, all in an E2E launch (its
  /// tests read them by position, and a launch is short). One halving apply can log thousands.
  nonisolated static let traceLimit = TestLaunch.isE2E() ? Int.max : 1000
  private static func keep(_ line: String, in log: inout [String]) {
    log.append(line)
    if log.count > traceLimit { log.removeFirst(log.count - traceLimit) }
  }
  private func noteRelay(_ line: String) { Self.keep(line, in: &relayConnects) }
  private func noteWake(_ line: String) { Self.keep(line, in: &relayWakes) }
  private func noteCopy(_ line: String) { Self.keep(line, in: &copyLog) }

  /// `identifier`: WebKit's storage for the clones (`WKWebExtensionController.Configuration`); `store`: the website data
  /// their requests use (the profile's); `pool`: the process pool of the profile's pages, which the clones' own web views
  /// (the relays' backgrounds) share; `cloneRoot`: the clones' folder.
  /// `chrome-extension` as WebKit's scheme for extensions' pages: registered once, before any controller or context
  /// (WebKit reads it then).
  private static let registersChromeScheme: Void = { WKWebExtension.MatchPattern.registerCustomURLScheme("chrome-extension") }()

  init(profile: ProfileKind, identifier: UUID, store: WKWebsiteDataStore, pool: WKProcessPool, cloneRoot: URL) {
    Self.registersChromeScheme
    let configuration = WKWebExtensionController.Configuration(identifier: identifier)
    configuration.defaultWebsiteDataStore = store
    // WebKit makes each extension web view from a copy of this configuration. Left to itself it has no process pool yet,
    // so each copy makes a pool of its own: every start of a relay's background then lists the Mac's installed fonts
    // again (a pool keeps that list once made; from macOS 26 it's made on the main thread, some 60 ms) and reuses no
    // process. The profile's own pool, whose pages made that list already, and the profile's store, as before.
    let views = WKWebViewConfiguration()
    views.processPool = pool
    views.websiteDataStore = store
    configuration.webViewConfiguration = views
    controller = WKWebExtensionController(configuration: configuration)
    self.profile = profile
    self.cloneRoot = cloneRoot
    listCopies = WebKitRuleListCopies(folder: cloneRoot.appendingPathComponent(WebKitRuleListCopies.folderName(identifier), isDirectory: true))
    super.init()
    controller.delegate = self
  }

  // MARK: Extensions

  /// Loads what `sources` has that isn't loaded here (or moved to another version or folder), applies changed grants and
  /// incognito in place, and unloads what it no longer has. `installed`: Chromium's installed extensions: one unloaded
  /// that isn't among them was uninstalled, and its WebKit data goes too (as Chromium's does).
  func sync(_ sources: [WebKitExtensionSource], installed: Set<String>? = nil) async {
    lastSources = sources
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

  private func apply(_ sources: [WebKitExtensionSource], installed given: Set<String>?) async {
    // A list that says nothing is installed, after one that had extensions this run, deletes nothing: it may be a list
    // read too early or wrong (the engine passes only a current one; this is the host's own guard). Unloads still follow
    // the sources; the data of an extension truly uninstalled last goes at the next launch's first sync.
    var installed = given
    if let list = given {
      if list.isEmpty, sawInstalled {
        installed = nil
        Self.log.info("an empty installed list after a non-empty one: no WebKit data removed at this sync")
      } else if !list.isEmpty {
        sawInstalled = true
      }
    }
    // Removals from the last sync end first: an extension installed again loads onto no leftover.
    let pending = removals
    removals = []
    for removal in pending { await removal.value }
    var wanted: [String: WebKitExtensionSource] = [:]
    for source in sources where wanted[source.id] == nil { wanted[source.id] = source }
    let bridge = WebKitExtensionBridge.shared
    var uninstalled = Set<String>()
    for (id, entry) in loaded where wanted[id]?.loadKey != entry.source.loadKey {
      relays.removeValue(forKey: id)?.disconnect()
      try? controller.unload(entry.context)
      loaded[id] = nil
      relayMayConnect[id] = nil
      mended.remove(id)
      listCopies.forget(id)
      compiling.remove(id)
      loadCompiling.remove(id)
      firstInstalls.remove(id)
      pausing[id] = nil
      resuming[id] = nil
      sentAllows[id] = nil
      sentStates[id] = nil
      appliedAllows[id] = nil
      pausesAtLoad[id] = nil
      forgetHeld(id)
      bridge.extensionUnloaded(id, on: pages)
      if wanted[id] == nil, let installed, !installed.contains(id) { uninstalled.insert(id) }
    }
    if !uninstalled.isEmpty { removeData(of: uninstalled) }
    // Every sync with Chromium's list: what it no longer has goes, loaded here or not. One unloaded by a sync that came
    // while Chromium still listed it (its uninstall not over yet) was left with its folder, which no later sync took; and
    // what was uninstalled while no host of this profile was there (no WebKit page of it this run) goes at the first.
    if let installed { removeData(notIn: installed) }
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
        folder = try await WebKitExtensionClone.make(from: source.folder, id: source.id, version: source.version, root: cloneRoot)
        // Counts only: its web-accessible pages given Dew's frame shim, and those whose own policy would block it.
        if let pages = WebKitExtensionClone.framePages(in: folder), pages.given + pages.blocked.count > 0 {
          noteCopy("\(source.id): frame pages with the shim \(pages.given), left as they are \(pages.blocked.count)")
        }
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
        // At Chrome's address for it: its frames in a WebKit page (an inline menu its content script makes with `getURL`)
        // load from this copy at the address its Chromium copy has, and Chromium's worker can open what `getURL` gives.
        if let base = URL(string: "chrome-extension://\(source.id)/") { context.baseURL = base }
        context.isInspectable = true
        // Private pages only when Chromium has it allowed in incognito in this profile.
        context.hasAccessToPrivateData = source.incognito
        Self.grant(source.grants, to: context)
        // WebKit puts its content scripts into the pages already open as it loads: Dew's handler must be there first, or
        // the shim there finds none and those scripts talk to WebKit's own runtime, which has no tabs.
        bridge.prepare(source.id, on: pages.filter { !$0.profile.isIncognito || source.incognito })
        // Its load compiles rules only when it declares rulesets: one without (content scripts only, or dynamic rules alone,
        // which compile when the relay applies them) gets no list file from WebKit, and counted as compiling it kept new
        // pages getting copies, and its file looked at every 2 s, for 15 minutes.
        let compilesAtLoad = Self.declaresRulesets(webExtension.manifest)
        let compiledBefore = compilesAtLoad ? await compiledListDate(source.id) : nil
        // A load whose rules hash as the list WebKit has (`WebKitListReuse`) uses it and compiles nothing: not counted as
        // compiling (new pages would get copies for 15 minutes, and its file be looked at every 2 s), though its file is
        // still watched below in case WebKit compiles after all.
        let reuses = compilesAtLoad && WebKitListReuse.expectsReuse(
          recorded: WebKitListReuse.read(at: reuseFile(source.id)), current: Self.listInputs(of: folder, sessionRules: nil),
          listExists: compiledBefore != nil)
        if compilesAtLoad, !reuses { loadCompiling.insert(source.id) }
        if reuses { noteCopy(Self.stamp() + "\(source.id) load uses its compiled list") }
        if compilesAtLoad, compiledBefore == nil {
          firstInstalls.insert(source.id)
          let id = source.id
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.firstInstallWindow)
            if let self, self.loaded[id]?.context === context { self.firstInstalls.remove(id) }
          }
        } else {
          firstInstalls.remove(source.id)
        }
        try controller.load(context)
        loaded[source.id] = (source, context, folder)
        // Its content scripts are on the open pages from here and can send at once: each page gets its stand-in now, not
        // once the rest of this sync's loads are done (their waits let a page's first message in first, and a message from
        // a page with no stand-in is refused).
        for page in pages { bridge.serve(page, extensions: applicable(to: page)) }
        // The site pauses Dew held for it last time: its list stays off their pages from the first navigation on, before
        // its relay's first state (WebKit's rules have only those compiled in, `compiledPauses`).
        if let keys = Self.readHeldPauses(compiledPausesFile(source.id)), !keys.isEmpty {
          compiledPauses[source.id] = ["dynamic": Set(keys)]
          // WebKit's list has them: a resume of one before its relay's first answer is still seen as one
          // (`pausesAtLoad`), and its list from before them comes back as the last load kept it (a resume gives it at once).
          pausesAtLoad[source.id] = Set(keys)
          let id = source.id, base = context.baseURL, stamp = Self.beforePauseStamp(folder)
          Task { @MainActor [weak self] in
            guard let self, self.loaded[id]?.context === context else { return }
            let restored = await self.listCopies.restoreBeforePause(id, baseURL: base, stamp: stamp)
            self.noteCopy(Self.stamp() + "\(id) list from before its pauses kept from the last launch: \(restored ? "restored" : "none (\(self.listCopies.restoreMiss[id] ?? "?"))")")
          }
        } else {
          listCopies.dropBeforePause(source.id)
        }
        if let sites = Self.readHeldPauses(heldPausesFile(source.id)), !sites.isEmpty {
          heldPauses[source.id] = sites
          noteCopy(Self.stamp() + "\(source.id) holds \(sites.count) site pause(s) from before its load")
          heldLoadedAt[source.id] = Date()
          // WebKit puts its list on the open pages once it has looked it up or compiled it, with no word to Dew (no API
          // lists a page's lists, and its add is its own C++ call): off now, and again over the next seconds.
          retakeHeld(source.id)
          watchHeld(source.id)
          retakeAfterLoad(source.id, context: context)
        }
        relayMayConnect[source.id] = context
        failures[source.id] = nil
        bridge.extensionLoaded(source.id, folder: folder, baseURL: context.baseURL)
        wakeRelay(source.id)
        if compilesAtLoad { watchForCopy(source.id, changedFrom: compiledBefore) }
      } catch {
        failures[source.id] = String(describing: error)
        loadCompiling.remove(source.id)
      }
    }
    // Each page runs what applies to it now (an extension loaded while it was open gets it a stand-in); a private page
    // whose click asked for one now allowed there loads again.
    for page in pages { bridge.serve(page, extensions: applicable(to: page)) }
    for id in allowedInPrivate { bridge.accessGranted(id, on: pages) }
  }

  /// Whether `manifest` declares static rulesets (`declarative_net_request.rule_resources`, one or more).
  nonisolated static func declaresRulesets(_ manifest: [String: Any]) -> Bool {
    ((manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [Any])?.isEmpty == false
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
    // Dew's relay (its background here, `WebKitExtensionClone.rewritten`): its native port is how what the Chromium copy
    // set up comes over. Dew's, whatever Chromium granted (a change of Chromium's grants mustn't take it).
    if WebKitExtensionClone.hasRelay(webExtension.manifest) {
      context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
      context.setPermissionStatus(.grantedExplicitly, for: .storage)
    }
  }

  /// An uninstalled extension's WebKit data (what WebKit kept for its clone: its compiled rules) goes, as Chromium's does:
  /// its folder in the controller's storage, once it's unloaded (WebKit's `removeData` keeps the folder and its record).
  private func removeData(of ids: Set<String>) {
    removals.append(Self.removeStorage(in: storageFolder) { ids.contains($0) })
    removeRecords { ids.contains($0) }
  }


  /// Whether a sync this run said an extension was installed (`apply`'s guard against an empty list).
  private var sawInstalled = false

  /// Folder removals under way: the next sync waits for them, so a reinstall right after an uninstall keeps its new data.
  private var removals: [Task<Void, Never>] = []

  /// The WebKit data of extensions Chromium no longer has (none of them is loaded here).
  private func removeData(notIn installed: Set<String>) {
    let loadedIDs = Set(loaded.keys)
    removals.append(Self.removeStorage(in: storageFolder) { !installed.contains($0) && !loadedIDs.contains($0) })
    removeRecords { !installed.contains($0) && !loadedIDs.contains($0) }
  }

  /// Every extension's WebKit data here goes (its profile was deleted; call after `unloadAll`).
  func removeAllData() {
    removals.append(Self.removeStorage(in: storageFolder) { _ in true })
    removeRecords { _ in true }
    listCopies.removeAll()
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

  /// WebKit's store of extension `id`'s dynamic and session rules (`DeclarativeNetRequestRules.db` and its journal) goes.
  /// An extension turned off while WebKit compiles a change of its rules leaves the store refusing every later change
  /// ("Failed to add dynamic rule"), through relaunches; cleared once that compile is long over (the mend, when a change
  /// is refused), its next load starts it anew and the relay sends the Chromium copy's whole state. Cleared right at the
  /// unload, while WebKit still compiles for it, the next load's relay never connected. Call with the extension unloaded.
  private func removeRulesStore(_ id: String, why: String) {
    let fm = FileManager.default
    if let folder = storageFolder?.appendingPathComponent(id, isDirectory: true),
       let names = try? fm.contentsOfDirectory(atPath: folder.path) {
      for name in names where name.hasPrefix("DeclarativeNetRequestRules.db") { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
    }
    noteRelay(Self.stamp() + "\(id) rules store cleared: \(why)")
    Self.log.info("\(id, privacy: .public)'s WebKit rules store cleared: \(why, privacy: .public)")
  }

  /// WebKit's refusals when its rules store can't take a change (adding a rule, deleting rules from it): the store is
  /// broken, not the rule. macOS 26 words the first as "Failed to add 0 rule." (its count of rules added), later ones
  /// "Failed to add dynamic rule". A rule WebKit finds invalid says so by its id ("Rule with id N is invalid") or names
  /// what it can't take, and is no sign.
  /// Not WebKit's cap ("Failed to add dynamic rules. Maximum number of dynamic and session rules exceeded."): a full
  /// store is not a broken one, and mending it changes nothing.
  nonisolated static let brokenStoreRefusals = [#"Failed to add dynamic rule\."#, #"Failed to add \d+ rules?\."#,
                                                #"Failed to delete rules from dynamic rules storage"#]
  nonisolated static func isBrokenStore(_ reason: String) -> Bool {
    brokenStoreRefusals.contains { reason.range(of: $0, options: .regularExpression) != nil }
  }

  /// A relay answer refused a rule because extension `id`'s rules store is broken (one not cleared at its unload, a quit
  /// that didn't get to): the copy unloaded, its store cleared, and loaded again, whose relay then applies the whole
  /// state. Once per load: a store still broken after is logged and left.
  private func mendRulesStore(_ id: String) {
    guard let entry = loaded[id], let sources = lastSources else { return }
    guard mended.insert(id).inserted else {
      noteRelay(Self.stamp() + "\(id) rules store still refuses rules after its mend: left")
      Self.log.error("\(id, privacy: .public)'s WebKit rules store still refuses rules after its mend")
      return
    }
    noteRelay(Self.stamp() + "\(id) mending its rules store")
    relays.removeValue(forKey: id)?.disconnect()
    try? controller.unload(entry.context)
    loaded[id] = nil
    relayMayConnect[id] = nil
    listCopies.forget(id)
    compiling.remove(id)
    loadCompiling.remove(id)
    pausing[id] = nil
    resuming[id] = nil
    sentAllows[id] = nil
    sentStates[id] = nil
    appliedAllows[id] = nil
    pausesAtLoad[id] = nil
    forgetHeld(id)
    relayed[id] = nil
    relayFailures[id] = nil
    WebKitExtensionBridge.shared.extensionUnloaded(id, on: pages)
    removeRulesStore(id, why: "its store refused a change")
    reloadAfterMend.insert(id)
    // And Dew's record of the rules last applied: it's of the broken store (what it held after its refusal), and kept,
    // the new store's first apply took the same rules as applied already (none held either way) and left them out.
    try? FileManager.default.removeItem(at: appliedFile(id))
    WebKitListReuse.clear(at: reuseFile(id))
    // Noted now, before anything can load it again (the engine's own sync can, before a task here runs): one file stat.
    if let file = storageFolder?.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName),
       let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date {
      staleLists[id] = date
    }
    Task { @MainActor [weak self] in await self?.sync(sources) }
  }

  /// The sources of what's loaded here (a test's look).
  var loadedSources: [WebKitExtensionSource] { loaded.values.map(\.source) }

  /// Extension `id`'s folder of WebKit data here (a test's look).
  func storedDataFolder(_ id: String) -> URL? { storageFolder?.appendingPathComponent(id, isDirectory: true) }

  /// Whether `id` has WebKit data here (the E2E): its storage folder, or Dew's copies of its list.
  func hasStoredData(_ id: String) -> Bool {
    (storageFolder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(id).path) } ?? false) || listCopies.hasFiles(id)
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
    for port in relays.values { port.disconnect() }
    relays.removeAll()
    for (id, entry) in loaded {
      try? controller.unload(entry.context)
      listCopies.forget(id)
    }
    mended.removeAll()
    staleLists.removeAll()
    loaded.removeAll()
    failures.removeAll()
    compiling.removeAll()
    loadCompiling.removeAll()
    firstInstalls.removeAll()
    heldPauses.removeAll()
    compiledPauses.removeAll()
    sentRuleHashes.removeAll()
    for watch in heldWatches.values { watch.cancel() }
    heldWatches.removeAll()
    heldOff.removeAll()
    staticTops.removeAll()
    pausing.removeAll()
    sentAllows.removeAll()
    sentStates.removeAll()
    appliedAllows.removeAll()
    pausesAtLoad.removeAll()
  }

  // MARK: Relays

  /// Each extension's relay (`WebKitExtensionShim.relaySource`, its background here) by id, while connected.
  private var relays: [String: WKWebExtension.MessagePort] = [:]
  /// The state last sent to each relay (nothing is sent again while it's the same).
  private var relayed: [String: String] = [:]
  /// What each relay last answered (a test's look): applied, and how many rules it refused.
  private(set) var relayAnswers: [String: [String: Any]] = [:]
  /// Each relay's answers in order, the last 200 (a test's look: how long each took).
  private(set) var relayAnswerHistory: [String: [[String: Any]]] = [:]
  /// A test's switch: every relay's asks of WebKit about a regex fail (each rule then goes to WebKit to judge).
  var testFailRegexAsks = false
  /// The last state on its way to a relay (each waits for the one before).
  private var relaySends: Task<Void, Never>?
  /// The read in flight for each extension (one at a time, so a later read never loses to an earlier one), and those
  /// asked for again meanwhile.
  private var relayReads: [String: UUID] = [:]
  private var relayReadAgain: Set<String> = []

  /// What extension `id`'s Chromium copy set up at run time (its rulesets turned on, static rules turned off, dynamic
  /// and session rules, registered content scripts) goes to its relay, read through a page's stand-in of this host
  /// (none yet: when one is ready, `WebKitExtensionBridge` asks again). One read at a time per extension; a change told
  /// meanwhile reads again once it's done.
  func relayState(_ id: String) {
    guard let port = relays[id], !port.isDisconnected else { return wakeRelay(id) }
    _ = port
    guard let browser = WebKitExtensionBridge.shared.readyStandInBrowser(of: self, allowingPrivate: loaded[id]?.source.incognito == true)
    else { return noteRelay(Self.stamp() + "\(id) read: no ready stand-in") }
    if relayReads[id] != nil {
      relayReadAgain.insert(id)
      return noteRelay(Self.stamp() + "\(id) read: one in flight, again after it")
    }
    let read = UUID()
    relayReads[id] = read
    /// This read is over: the next one, if one was asked for.
    @MainActor func done(_ host: WebKitExtensionHost) {
      guard host.relayReads[id] == read else { return }
      host.relayReads[id] = nil
      if host.relayReadAgain.remove(id) != nil { host.relayState(id) }
    }
    let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: id) { [weak self] ok, json in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard self.relayReads[id] == read else { return self.noteRelay(Self.stamp() + "\(id) read: answered after its 15 s, dropped") }
        if !ok { self.noteRelay(Self.stamp() + "\(id) read: failed") }
        // Compared and parsed off the main thread: a blocker's state can be megabytes (uBlock Origin Lite's session
        // rules), and the main thread is Chromium's UI thread too. The read stays in flight until this ends, so states
        // are still handled one at a time, in order.
        let last = self.relayed[id]
        Task { @MainActor [weak self] in
          let parsed = await Task.detached(priority: .userInitiated) { () -> (same: Bool, state: WebKitExtensionBridge.JSONBox?) in
            guard ok else { return (false, nil) }
            if json == last { return (true, nil) }
            return (false, ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]).map(WebKitExtensionBridge.JSONBox.init))
          }.value
          guard let self else { return }
          self.relayAnswer(id, read: read, json: json, same: parsed.same, state: parsed.state?.value, done: done)
        }
      }
    }
    if !started {
      relayReads[id] = nil
      relayed[id] = nil
      return
    }
    // A read that never answers (its profile going away) doesn't hold the next ones.
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(15))
      if let self { done(self) }
    }
  }

  /// A state read's answer, parsed (`state`; nil when the read failed or the state didn't parse, `same` when it's the
  /// state last sent): sent to the relay, its rulesets rewritten first. `done` ends the read.
  private func relayAnswer(_ id: String, read: UUID, json: String, same: Bool, state parsed: [String: Any]?,
                           done: @escaping @MainActor (WebKitExtensionHost) -> Void) {
    guard relayReads[id] == read else { return noteRelay(Self.stamp() + "\(id) read: answered after its 15 s, dropped") }
    defer { done(self) }
    if same { noteRelay(Self.stamp() + "\(id) read: the same state") }
    guard !same, let port = relays[id], !port.isDisconnected, var state = parsed, let entry = loaded[id] else { return }
    _ = port
    self.relayed[id] = json
    // Static rules Chromium's copy turned off: left out of the clone's ruleset files (a big ruleset is a big file,
    // so off the main thread), then sent with the rest.
    let disabled = ((state["disabledRules"] as? [String: [Int]]) ?? [:]).mapValues(Set.init)
    let clone = entry.clone, original = entry.source.folder
    // One at a time, in order: a ruleset rewritten for one state is read again with that state, never skipped.
    let previous = self.relaySends
    self.relaySends = Task { [weak self] in
      await previous?.value
      let (reload, rewriteError) = await Task.detached(priority: .userInitiated) { () -> ([String], String?) in
        do {
          return (try await WebKitExtensionClone.applyDisabledRules(disabled, clone: clone, original: original), nil)
        } catch {
          Self.log.error("static rules turned off in \(id, privacy: .public) not applied to its WebKit copy: \(String(describing: error), privacy: .public)")
          return ([], String(describing: error))
        }
      }.value
      guard let self, let port = self.relays[id], !port.isDisconnected else { return }
      // Site pauses Dew applies itself: out of what WebKit gets (no compile), their sites held.
      state = await self.holdPauses(id, in: state, clone: clone)
      // A mended copy: its rulesets turned on again by a call (WebKit says they're on but compiled none after its store
      // went: no list file, so new pages got none of its rules, static or dynamic), until an apply of it landed.
      let reloadAll = self.reloadAfterMend.contains(id) ? (state["enabledRulesets"] as? [String] ?? []) : []
      state["rulesetsToReload"] = Array(Set(reload + reloadAll)).sorted()
      // Its answer says so (an error: the state goes again, its rewrite tried again), not that all applied.
      if let rewriteError { state["rewriteError"] = rewriteError }
      let hash = Self.dynamicHash(state)
      // The relay leaves WebKit's dynamic rules as they are when they're this state's (the record says so) and nothing
      // sent before is still unanswered: one that is can change them before this state runs (a pause still applying
      // when its resume is sent, the record still the state from before the pause).
      let record = (try? JSONSerialization.jsonObject(with: Data(contentsOf: self.appliedFile(id)))) as? [String: Any]
      if self.relaySentDynamic[id]?.isEmpty != false, record?["hash"] as? String == hash, record?["webkit"] as? String == Self.webKitVersion,
         let ids = record?["ids"] as? [Int] {
        state["dynamicApplied"] = ids
      }
      state["dynamicHash"] = hash
      state["webkitTabIds"] = WebKitExtensionBridge.shared.standInTabIDs(of: self)
      if self.firstInstalls.contains(id) { state["firstInstall"] = true }
      if let waits = Self.testBusyWaits { state["busyWaits"] = waits }
      if let fails = Self.testFailCalls { state["failCalls"] = fails }
      if self.testFailRegexAsks { state["failRegexAsks"] = true }
      state["seq"] = self.nextStateSeq
      self.nextStateSeq += 1
      self.notePause(id, state)
      self.relaySentDynamic[id, default: []].append(hash)
      // Until it applied, WebKit's rules are unknown: a load meanwhile (a relaunch mid-call) counts as compiling.
      WebKitListReuse.clear(at: self.reuseFile(id))
      self.noteRelay(Self.stamp() + "\(id) sent a state")
      port.sendMessage(state) { [weak self] error in
        if let error { MainActor.assumeIsolated { self?.noteRelay(Self.stamp() + "\(id) send failed: \(error)") } }
      }
      self.dropIfSilent(id, port)
    }
  }

  /// The relay's waits while WebKit is busy, for an E2E run that sets them (`DEW_E2E_RELAY_BUSY_WAITS`: ms, comma
  /// separated, or `none`), to reach a give-up quickly; nil otherwise (the relay's own), and always outside E2E.
  nonisolated static let testBusyWaits: [Int]? = {
    guard TestLaunch.isE2E(), let value = ProcessInfo.processInfo.environment["DEW_E2E_RELAY_BUSY_WAITS"] else { return nil }
    return value.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
  }()

  /// For an E2E run that sets it (`DEW_E2E_RELAY_FAIL_CALLS`): the relay's first rules calls, this many, come back as
  /// WebKit's busy refusal without reaching WebKit, through the relay's own retry and Dew's give-up; nil otherwise, and
  /// always outside E2E.
  nonisolated static let testFailCalls: Int? = {
    guard TestLaunch.isE2E(), let value = ProcessInfo.processInfo.environment["DEW_E2E_RELAY_FAIL_CALLS"] else { return nil }
    return Int(value.trimmingCharacters(in: .whitespaces))
  }()

  /// The dynamic rules' hash of each state sent to a relay and not answered yet, in order (an answer is for the first).
  private var relaySentDynamic: [String: [String]] = [:]

  /// The record, in the clone, of the dynamic rules last applied to WebKit's copy (their hash, and the ids WebKit then
  /// had): WebKit keeps them across launches, and the same rules aren't applied again (each call is a compile).
  static let relayAppliedFileName = ".dew-relay-applied"
  /// The WebKit the record (`relayAppliedFileName`) was made with, as the relay's refusal memory keeps its user agent: a
  /// record from another WebKit isn't trusted (a macOS update can take rules the old one left out, at its cap), so the
  /// next state applies in full once.
  nonisolated static var webKitVersion: String { WebKitExtensionShim.webKitBuild }

  /// The inputs of a load's rule list in `clone` (`WebKitListReuse`) besides WebKit's own store, with `sessionRules`.
  static func listInputs(of clone: URL, sessionRules: Int?) -> WebKitListReuse.Inputs {
    let read = { (name: String) in (try? String(contentsOf: clone.appending(path: name), encoding: .utf8)) ?? "" }
    return WebKitListReuse.Inputs(webkit: webKitVersion, clone: read(WebKitExtensionClone.stampFileName),
                                  disabled: read(WebKitExtensionClone.disabledRulesFileName), sessionRules: sessionRules)
  }

  static func dynamicHash(_ state: [String: Any]) -> String {
    rulesHash(state["dynamicRules"] as? [Any] ?? [])
  }

  static func rulesHash(_ rules: [Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: rules, options: .sortedKeys)) ?? Data()
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Failed applies in a row, per extension.
  private var relayFailures: [String: Int] = [:]

  /// A relay's answer: one that didn't apply everything is read and sent again in 10 s (the same state included: Dew
  /// otherwise sends only a change), at most three times in a row.
  private func relayAnswered(_ id: String, applied: Bool, answer: [String: Any]) {
    let hash = relaySentDynamic[id]?.isEmpty == false ? relaySentDynamic[id]?.removeFirst() : nil
    let report = answer["report"] as? [String: Any] ?? [:]
    if report["superseded"] as? Bool == true { return }
    // A pause the extension made for one tab that is a WebKit page: WebKit can't keep it to that tab (the rule is left
    // out), so Dew says so, once for each extension and page, on that page.
    for pause in report["tabPauses"] as? [[String: Any]] ?? [] {
      let tabIDs = Set((pause["tabIds"] as? [NSNumber] ?? []).map(\.intValue))
      for page in WebKitExtensionBridge.shared.pages(withTabIDs: tabIDs, of: self) {
        let key = "\(id)|\(ObjectIdentifier(page).hashValue)"
        guard !tabPausesTold.contains(key) else { continue }
        Self.log.info("\(id, privacy: .public) paused itself for a WebKit page's tab (rule \(String(describing: pause["id"] ?? "-"), privacy: .public)): left out")
        if Self.onTabPause?(id, page) == true { tabPausesTold.insert(key) }
      }
    }
    // The state the relay applied says which it was (an answer for a superseded state comes before the one running).
    // Written only when its dynamic step applied: no error, and no refusal from a broken store (a refusal that names no
    // rule). Otherwise the next identical state would be taken as applied and its dynamic rules left out.
    let brokenStore = (report["refusals"] as? [[String: Any]] ?? []).contains { ($0["reason"] as? String).map(Self.isBrokenStore) == true }
    if !brokenStore, let hash = report["dynamicHash"] as? String ?? hash, let ids = report["dynamicIds"] as? [Int],
       report["errors"].map({ ($0 as? [String: Any])?["dynamic"] == nil }) ?? true,
       loaded[id] != nil,
       let data = try? JSONSerialization.data(withJSONObject: ["hash": hash, "ids": ids, "webkit": Self.webKitVersion] as [String: Any]) {
      try? data.write(to: appliedFile(id), options: .atomic)
    }
    if applied {
      relayFailures[id] = nil
      // What the next load's list depends on, now that WebKit holds this state's rules (see `apply`).
      if !brokenStore, (report["errors"] as? [String: Any] ?? [:]).isEmpty, relaySentDynamic[id]?.isEmpty != false,
         let clone = loaded[id]?.clone {
        WebKitListReuse.write(Self.listInputs(of: clone, sessionRules: WebKitListReuse.sessionRulesHeld(report: report)), at: reuseFile(id))
      }
      return
    }
    let failures = relayFailures[id, default: 0] + 1
    relayFailures[id] = failures
    Self.log.error("\(id, privacy: .public)'s WebKit copy didn't apply its state (try \(failures)): \(String(describing: answer["report"] ?? answer["error"] ?? ""), privacy: .public)")
    guard failures <= 3 else {
      // Given up for now, never for good: the state goes again at the extension's next change (`stateChanged`) or when
      // its compiled list is next written (a compile of its landed), whichever comes first.
      noteRelay(Self.stamp() + "\(id) gave up after \(failures - 1) tries; again at its next change or compile")
      resendAfterCompile(id)
      return
    }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard let self else { return }
      self.relayed[id] = nil
      self.relayState(id)
    }
  }

  /// Extension `id` paused itself for the tab of WebKit page `page` (a rule for that one tab, which WebKit can't keep to
  /// it): the app tells the person, and returns whether it did (only while the page is in front).
  static var onTabPause: (@MainActor (_ id: String, _ page: WebKitBrowserHandle) -> Bool)?
  /// Extension and page pairs already told (`onTabPause`).
  private var tabPausesTold: Set<String> = []

  /// When each relay was last woken, and for which load of its extension; a wake held back till the 10 s are up.
  private var relayWoken: [String: (at: Date, context: WKWebExtensionContext)] = [:]
  /// The loads of each extension whose relay may connect now: the first port of a load, and the first after each start
  /// Dew asks for (`wakeRelay`). Any other `connectNative` (one of the extension's own pages that kept WebKit's, the
  /// frame shim hides it) is refused, so nothing but Dew's relay holds the port.
  private var relayMayConnect: [String: WKWebExtensionContext] = [:]
  private var relayWakeLater: [String: Task<Void, Never>] = [:]

  /// Extension `id`'s relay started, if it has one and it isn't connected: WebKit starts a background by itself only at
  /// an install (a load of the same version again, as at every launch, waits for an event), and stops one whose process
  /// ended (an idle one too, but the relay's word every minute keeps it from that).
  /// Once in 10 s at most; the relay connects as it starts (`connectUsing`), and gets the state then.
  private func wakeRelay(_ id: String, attempt: Int = 1) {
    guard let context = loaded[id]?.context, WebKitExtensionClone.hasRelay(context.webExtension.manifest),
          relays[id].map({ $0.isDisconnected }) ?? true else { return }
    // Once in 10 s at most for the same load of the extension; one held back is done when the 10 s are up.
    let since = Date().timeIntervalSince(relayWoken[id]?.at ?? .distantPast)
    if attempt == 1, relayWoken[id]?.context === context, since <= 10 {
      guard relayWakeLater[id] == nil else { return }
      relayWakeLater[id] = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(10 - since + 0.1))
        self?.relayWakeLater[id] = nil
        self?.wakeRelay(id)
      }
      return
    }
    relayWoken[id] = (Date(), context)
    relayMayConnect[id] = context
    var answered = false
    context.loadBackgroundContent { [weak self] error in
      MainActor.assumeIsolated {
        answered = true
        guard let self else { return }
        self.noteWake(Self.stamp() + "\(id) try \(attempt): \(error.map { String(describing: $0) } ?? "started")")
        if let error {
          Self.log.error("\(id, privacy: .public)'s relay didn't start (try \(attempt)): \(String(describing: error), privacy: .public)")
        }
      }
    }
    // Tried again 5 s later, six times in all, until its relay connects, whether or not WebKit answered this start: it
    // can refuse while the extension is still loading, answer a start while the background it's ending is still there
    // (no relay then follows), or not answer at all (a start asked as its background's process ends).
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(5))
      guard let self, self.loaded[id]?.context === context, self.relays[id].map({ $0.isDisconnected }) ?? true else { return }
      self.noteWake(Self.stamp() + "\(id) no relay 5 s after try \(attempt)\(answered ? "" : " (WebKit didn't answer the start)")")
      guard attempt < Self.relayWakeTries else {
        // WebKit can stop answering starts altogether (its background's process gone while one of the extension's frames
        // was in a page; loading its copy again doesn't bring it back): its run-time rules and scripts then wait for
        // Dew's next launch. Logged, so it shows in a report.
        Self.log.error("\(id, privacy: .public)'s relay didn't connect after \(attempt) starts\(answered ? "" : ", the last unanswered")")
        self.noteWake(Self.stamp() + "\(id) no relay after \(attempt) tries: waits for its extension's next change")
        return
      }
      self.wakeRelay(id, attempt: attempt + 1)
    }
  }

  /// Ports that said something since they were taken (the relay says "connected" in the turn it connects).
  private var relayHeard: Set<ObjectIdentifier> = []

  /// A port that has said nothing at all since it was taken, 15 s after a state was sent to it, isn't the relay (which
  /// says "connected" at once; one of the extension's own pages that called `connectNative` as the relay started): let
  /// go, and the relay started again, so it gets the port. A relay that's slow to answer a state is never let go: it
  /// spoke as it connected.
  private func dropIfSilent(_ id: String, _ port: WKWebExtension.MessagePort) {
    Task { @MainActor [weak self, weak port] in
      try? await Task.sleep(for: .seconds(15))
      guard let self, let port, self.relays[id] === port, !port.isDisconnected, !self.relayHeard.contains(ObjectIdentifier(port)) else { return }
      self.noteRelay(Self.stamp() + "\(id) let go: no answer to a state in 15 s")
      self.relays[id] = nil
      self.relayed[id] = nil
      self.compiling.remove(id)
      port.disconnect()
      self.wakeRelay(id)
    }
  }

  /// The starts of a relay's background, 5 s apart, before Dew waits for the extension's next change.
  static let relayWakeTries = 6

  /// What each start of a relay returned, in order (a test's look).
  private(set) var relayWakes: [String] = []
  /// Each relay port offered, taken or refused, in order (a test's look).
  private(set) var relayConnects: [String] = []
  nonisolated static func stamp() -> String { String(format: "%.1f ", Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10000)) }

  /// The extensions whose relay is connected now (a test's look).
  var connectedRelays: [String] { relays.filter { !$0.value.isDisconnected }.keys.sorted() }

  /// Each extension's wait for its Chromium copy to settle: when the first change of a burst came, and the read due.
  private var relayBursts: [String: (since: Date, read: Task<Void, Never>)] = [:]

  /// Extension `id`'s Chromium copy changed what it set up at run time: read and sent once it has been quiet for 400 ms
  /// (2 s after the burst's first change at most), so a burst (an extension turning every ruleset off, then each back on)
  /// is applied as its end only. Each apply in WebKit can be a compile of tens of seconds.
  /// Extension `id`'s state again once its compiled list is written again (15 minutes at most; its next change sends
  /// it anyway).
  private func resendAfterCompile(_ id: String) {
    guard let context = loaded[id]?.context else { return }
    Task { @MainActor [weak self] in
      let before = await self?.compiledListDate(id)
      let started = Date()
      while Date().timeIntervalSince(started) < 900 {
        try? await Task.sleep(for: .seconds(2))
        guard let self, self.loaded[id]?.context === context, (self.relayFailures[id] ?? 0) > 3 else { return }
        if await self.compiledListDate(id) != before {
          self.relayFailures[id] = nil
          self.relayed[id] = nil
          self.noteRelay(Self.stamp() + "\(id) its compile landed: the state again")
          self.relayState(id)
          return
        }
      }
    }
  }

  func stateChanged(_ id: String) {
    // A change starts the tries afresh (one given up included).
    relayFailures[id] = nil
    let since = relayBursts[id]?.since ?? Date()
    relayBursts[id]?.read.cancel()
    let wait = max(0, min(0.4, 2 - Date().timeIntervalSince(since)))
    let read = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(wait))
      guard !Task.isCancelled, let self else { return }
      self.relayBursts[id] = nil
      self.relayState(id)
    }
    relayBursts[id] = (since, read)
  }

  /// Every connected relay's state again (a stand-in became ready, or its profile's extensions changed).
  func relayAll() {
    for id in relays.keys { relayState(id) }
  }

  // MARK: Rule list copies

  /// Extension `id`'s copy made again from WebKit's file (`listCopies`). After a compile landed (`landed`), WebKit may
  /// still be writing the file: tried again, up to 5 times a second apart, until it changed. On macOS 15 the new copy
  /// also goes on every open page (WebKit's own add reaches only the pages open when the extension loaded).
  private func refreshCopy(_ id: String, landed: Bool = false) {
    guard let storage = storageFolder, let entry = loaded[id] else { return }
    let base = entry.context.baseURL
    let file = storage.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName)
    let before = listCopies.copies[id]?.modified
    Task { @MainActor [weak self] in
      for attempt in 0..<(landed ? 5 : 1) {
        if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
        guard let self, self.loaded[id]?.context === entry.context else { return }
        guard await self.mayCopy(id) else { continue }
        let ok = await self.listCopies.refresh(id, from: file, baseURL: base)
        let modified = self.listCopies.copies[id]?.modified
        if ok, !landed || modified != before {
          self.noteCopy(Self.stamp() + "\(id) copied")
          if modified != before { self.putCopyOnOpenPages(id) }
          return
        }
        if !ok, attempt == 0 { self.noteCopy(Self.stamp() + "\(id) no copy (no compiled list file, or it didn't open)") }
      }
    }
  }

  /// Mended extensions whose rulesets the next state turns on by a call (`rulesetsToReload`), until an apply of it lands.
  private var reloadAfterMend: Set<String> = []

  /// The compiled list each mended extension had at its mend (its date): built from the broken store, it's never copied
  /// (a copy from it would give new pages a list without the rules the store refused). Copies come again from WebKit's
  /// next write; until then new pages get no copy of that extension.
  private var staleLists: [String: Date] = [:]

  /// Whether extension `id`'s compiled list may be copied now: not the one from before its mend.
  private func mayCopy(_ id: String) async -> Bool {
    guard let stale = staleLists[id] else { return true }
    guard await compiledListDate(id) == stale else { staleLists[id] = nil; return true }
    noteCopy(Self.stamp() + "\(id) no copy: its compiled list is from before its mend")
    return false
  }

  /// When WebKit last wrote extension `id`'s compiled list (nil: none yet), read off the main thread.
  private func compiledListDate(_ id: String) async -> Date? {
    guard let storage = storageFolder else { return nil }
    return await WebKitRuleListCopies.modificationDate(storage.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName))
  }

  /// Extension `id` just loaded, its compiled list last written at `before`: a copy of what's there now (the list from
  /// before, while WebKit compiles), then, once WebKit wrote the file again (its load compile landed; a first install has
  /// no file until then), a copy of that and the load's compile over (`loadCompiling`). 15 minutes at most. Woken only by
  /// WebKit's writes to the file once its folder is there; looked at every 2 s only until WebKit makes the folder (a first
  /// install), so an idle app isn't woken for the rest of the 15 minutes.
  private func watchForCopy(_ id: String, changedFrom before: Date?) {
    guard let storage = storageFolder, let context = loaded[id]?.context else { loadCompiling.remove(id); return }
    let file = storage.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName)
    // Woken as WebKit writes the file (a held pause's list comes off its sites' pages as soon as it lands).
    let firstWatch = WebKitListFileWatch(folder: file.deletingLastPathComponent(), file: file)
    Task { @MainActor [weak self] in
      var watch = firstWatch
      let started = Date()
      defer {
        watch.cancel()
        if let self, self.loaded[id]?.context === context { self.loadCompiling.remove(id); self.firstInstalls.remove(id) }
      }
      if before != nil, let self, await self.mayCopy(id), await self.listCopies.refresh(id, from: file, baseURL: context.baseURL) {
        self.noteCopy(Self.stamp() + "\(id) copied (the list from before its load)")
      }
      while Date().timeIntervalSince(started) < 900 {
        guard let self, self.loaded[id]?.context === context else { return }
        let date = await self.compiledListDate(id)
        if let date, date != before {
          if await self.mayCopy(id), await self.listCopies.refresh(id, from: file, baseURL: context.baseURL) {
            self.noteCopy(Self.stamp() + "\(id) copied (its load compile landed)")
            self.putCopyOnOpenPages(id)
            self.retakeHeld(id)
          } else {
            self.noteCopy(Self.stamp() + "\(id) no copy (its compiled list didn't open)")
          }
          return
        }
        if !watch.watchesFolder, FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) {
          // WebKit made the folder since: watched from now on, the file looked at once more first (a write before the
          // new watch began). A folder that can't be opened (no file descriptors left) is tried again after the 2 s wait.
          watch.cancel()
          watch = WebKitListFileWatch(folder: file.deletingLastPathComponent(), file: file)
          if watch.watchesFolder { continue }
        }
        await watch.next(timeout: Self.copyWatchWait(watchesFolder: watch.watchesFolder, elapsed: Date().timeIntervalSince(started)))
      }
    }
  }

  /// How long a load's copy watch waits for WebKit's next write before it looks at the file itself: the rest of its 15
  /// minutes once its folder is watched (a write wakes it at once), 2 s while there's no folder to watch.
  nonisolated static func copyWatchWait(watchesFolder: Bool, elapsed: TimeInterval) -> Duration {
    watchesFolder ? .milliseconds(Int(max(1, 900 - elapsed) * 1000)) : .seconds(2)
  }

  /// On macOS 15, extension `id`'s new copy on every open page it applies to (WebKit's own add reaches only the pages open
  /// when the extension loaded). Not on a page whose site it's pausing, or that is loading one (its list stays off until
  /// WebKit's compile of the pause lands); a page on a site it's resuming gets its list from before the pause, as
  /// `resume` gave it.
  private func putCopyOnOpenPages(_ id: String) {
    guard WebKitRuleListCopies.givesEveryNewPage, let entry = loaded[id] else { return }
    let open = pages.filter { !$0.profile.isIncognito || entry.source.incognito }
    var paused = 0, resumed = 0
    for page in open {
      let host = page.webView.url?.host?.lowercased()
      if listsOffForNavigation[ObjectIdentifier(page)]?.contains(id) == true || heldOff[ObjectIdentifier(page)]?.contains(id) == true
        || host.map({ Self.site($0, isIn: (pausing[id] ?? []) + (heldPauses[id] ?? [])) }) == true {
        paused += 1
        continue
      }
      if host.map({ Self.site($0, isIn: resuming[id] ?? []) }) == true, listCopies.hasBeforePause(id) {
        listCopies.giveBeforePause(to: page.webView.configuration.userContentController, id: id)
        resumed += 1
        continue
      }
      listCopies.give(to: page.webView.configuration.userContentController, ids: [id])
    }
    noteCopy(Self.stamp() + "\(id) copy put on \(open.count - paused - resumed) open pages"
      + (paused > 0 ? ", not \(paused) on sites it's pausing" : "") + (resumed > 0 ? ", \(resumed) its list from before the pause" : ""))
  }

  /// The copies a new page gets, on its content controller before its first load: every loaded extension's (on a
  /// private page, those allowed there) on macOS 15, or while any extension's rules compile; but not an extension pausing
  /// the site `initialURL` is on (its page goes without that list until WebKit's compile lands, with the pause in it).
  func giveCopies(to configuration: WKWebViewConfiguration, initialURL: URL?, privatePage: Bool) {
    guard WebKitRuleListCopies.givesEveryNewPage || anyCompiling, !listCopies.copies.isEmpty else { return }
    let allowed = Set(loaded.filter { !privatePage || $0.value.source.incognito }.keys)
    let host = initialURL?.host?.lowercased()
    let paused = Set(pausing.filter { _, sites in host.map { Self.site($0, isIn: sites) } ?? false }.keys)
      .union(heldPauses.filter { _, sites in host.map { Self.site($0, isIn: sites) } ?? false }.keys)
    // Resuming the site and holding the list from before the pause: that list instead of its copy (one without keeps its
    // copy).
    let resumed = Set(resuming.filter { _, sites in host.map { Self.site($0, isIn: sites) } ?? false }.keys).intersection(allowed)
      .filter { listCopies.hasBeforePause($0) }
    let given = listCopies.give(to: configuration.userContentController, ids: allowed, except: paused.union(resumed))
    for id in resumed { listCopies.giveBeforePause(to: configuration.userContentController, id: id) }
    noteCopy(Self.stamp() + "a new page got \(given.count) copies \(given)" + (paused.isEmpty ? "" : ", not \(paused.sorted()) (pausing its site)")
      + (resumed.isEmpty ? "" : ", \(resumed.sorted()) from before the pause (resuming its site)"))
  }

  /// A site pause in the state about to go to extension `id`'s relay (an `allowAllRequests` rule for a site, new since
  /// the last state): its list comes off that site's open pages at once (WebKit puts it back, with the pause in it, when
  /// the compile lands), and new pages there go without its copy until then.
  private func notePause(_ id: String, _ state: [String: Any]) {
    let rules = ((state["dynamicRules"] as? [[String: Any]]) ?? []) + ((state["sessionRules"] as? [[String: Any]]) ?? [])
    var allows: [String: [String]] = [:]
    for rule in rules {
      let sites = Self.pausedSites(rule)
      guard !sites.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rule, options: .sortedKeys) else { continue }
      allows[String(decoding: data, as: UTF8.self)] = sites
    }
    sentAllows[id] = allows
    if let seq = state["seq"] as? Int { sentStates[id, default: []].append((seq, Set(allows.keys))) }
    notePauses(id)
  }

  /// The site pauses and resumes of the state last sent to extension `id`'s relay, against the state WebKit last
  /// applied: at a send, and again when an older state's apply lands while that one still waits (WebKit's landing put
  /// that older state's list on the pages; `again` says so in the log).
  private func notePauses(_ id: String, again: Bool = false) {
    guard let allows = sentAllows[id] else { return }
    // Only against a state WebKit already applied for this extension: before that, the state says what its rules are
    // (an allowlist arriving with them), not that a site was just paused. An allowlist update counted as a pause only
    // lifts early what the landed rules allow.
    guard let applied = appliedAllows[id] ?? pausesAtLoad[id] else { return }
    // A resume: a site pause WebKit applied that this state no longer has. Its pages get the list from before the pause
    // at once, as a pause takes the list off at once, until WebKit's compile of the resume lands.
    // A site Dew holds isn't one: its rule left WebKit's state because Dew applies it now (a pause WebKit compiled before
    // Dew held them), not because the extension resumed it.
    let resumed = applied.subtracting(allows.keys).flatMap { key -> [String] in
      ((try? JSONSerialization.jsonObject(with: Data(key.utf8))) as? [String: Any]).map(Self.pausedSites) ?? []
    }.filter { !(heldPauses[id] ?? []).contains($0) }
    if !resumed.isEmpty { resume(id, sites: resumed, again: again) }
    guard appliedAllows[id] != nil else { return }
    // A site paused again while its resume compiles: WebKit's applied state still has the pause, so it isn't new against
    // it, but its pages have the list from before the pause. Out of `resuming`, and paused as any new pause.
    let pausedNow = Set(allows.values.flatMap { $0 })
    let repaused = (resuming[id] ?? []).filter { pausedNow.contains($0) }
    if !repaused.isEmpty {
      let left = (resuming[id] ?? []).filter { !pausedNow.contains($0) }
      resuming[id] = left.isEmpty ? nil : left
    }
    let sites = Array(Set(allows.filter { !applied.contains($0.key) }.values.flatMap { $0 } + repaused))
    guard !sites.isEmpty, WebKitRuleListCopies.available, let entry = loaded[id] else { return }
    pausing[id] = Array(Set((pausing[id] ?? []) + sites))
    // The list as it is now, before this pause compiles in (kept at the first of the pauses in force).
    if !listCopies.hasBeforePause(id), let storage = storageFolder {
      let file = storage.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName)
      let base = entry.context.baseURL, context = entry.context, stamp = Self.beforePauseStamp(entry.clone)
      Task { @MainActor [weak self] in
        // Kept only while this load of it is (not unloaded, its profile's data not removed, meanwhile).
        await self?.listCopies.keepBeforePause(id, from: file, baseURL: base, stamp: stamp) { [weak self] in self?.loaded[id]?.context === context }
      }
    }
    let onSite = pages.filter { page in
      (!page.profile.isIncognito || entry.source.incognito) && (page.webView.url?.host?.lowercased()).map { Self.site($0, isIn: sites) } == true
    }
    for page in onSite { _ = page.webView.configuration.userContentController.perform(WebKitRuleListCopies.removeSelector, with: id) }
    noteCopy(Self.stamp() + "\(id) pausing \(sites.count) site(s): its list off \(onSite.count) open pages there" + (again ? " (again: an earlier state landed)" : ""))
  }

  /// Extension `id` resumed `sites`: its list from before the pause back on their open pages at once (when one was kept).
  private func resume(_ id: String, sites: [String], again: Bool = false) {
    guard let entry = loaded[id], listCopies.hasBeforePause(id) else { return }
    resuming[id] = Array(Set((resuming[id] ?? []) + sites))
    let onSite = pages.filter { page in
      (!page.profile.isIncognito || entry.source.incognito) && heldOff[ObjectIdentifier(page)]?.contains(id) != true
        && (page.webView.url?.host?.lowercased()).map { Self.site($0, isIn: sites) } == true
    }
    for page in onSite { listCopies.giveBeforePause(to: page.webView.configuration.userContentController, id: id) }
    noteCopy(Self.stamp() + "\(id) resuming \(sites.count) site(s): its list from before the pause on \(onSite.count) open pages" + (again ? " (again: an earlier state landed)" : ""))
  }

  /// `page` (of this host) is about to load `url` in its main frame (a typed address, a link, a new tab's first load):
  /// on a site an extension is pausing, that extension's list comes off it first, as off the site's open pages.
  func pageNavigating(_ page: WebKitBrowserHandle, to url: URL) {
    let host = url.host?.lowercased()
    if switchHeld(on: page, host: host) == .off {
      noteCopy("list off a page loading a site held paused")
      // A navigation WebKit drops before it starts reports no end: once the page is idle, its switch as the page it shows.
      Task { @MainActor [weak self, weak page] in
        for delay in [1.0, 5.0] {
          try? await Task.sleep(for: .seconds(delay))
          guard let self, let page, !page.webView.isLoading else { continue }
          let shown = page.webView.backForwardList.currentItem?.url ?? page.webView.url
          if self.switchHeld(on: page, host: shown?.host?.lowercased()) == .back { self.noteCopy("list back on an idle page whose navigation to a site held paused didn't happen") }
        }
      }
    }
    guard !pausing.isEmpty || !resuming.isEmpty, let host else { return }
    for (id, sites) in resuming where Self.site(host, isIn: sites) && !Self.site(host, isIn: heldPauses[id] ?? []) {
      guard let entry = loaded[id], !page.profile.isIncognito || entry.source.incognito else { continue }
      listCopies.giveBeforePause(to: page.webView.configuration.userContentController, id: id)
    }
    for (id, sites) in pausing where Self.site(host, isIn: sites) {
      guard let entry = loaded[id], !page.profile.isIncognito || entry.source.incognito else { continue }
      _ = page.webView.configuration.userContentController.perform(WebKitRuleListCopies.removeSelector, with: id)
      listsOffForNavigation[ObjectIdentifier(page), default: []].insert(id)
      noteCopy("\(id) list off a page loading a site it's pausing")
    }
  }

  /// The lists taken off each page for a navigation to a paused site, until it commits.
  private var listsOffForNavigation: [ObjectIdentifier: Set<String>] = [:]

  /// `page`'s main-frame navigation committed, or failed, stopped or became a download before it did: a list taken off
  /// for it stays off (WebKit puts it back with the pause in it when the compile lands), or goes back on as its copy
  /// (the page stays where it was). Not while the page is still loading a site that extension pauses: a newer navigation
  /// there, decided before WebKit failed the one it replaced, keeps it off.
  /// `becameDownload`: the navigation turned into a download (WebKit still says the load's address then).
  func pageNavigationEnded(_ page: WebKitBrowserHandle, committed: Bool, becameDownload: Bool = false) {
    let key = ObjectIdentifier(page)
    // A navigation that didn't happen leaves the page where it was: a held pause's switch as that site has it (a newer
    // navigation, still loading, set its own).
    // Where it was: the page it shows (WebKit can still say the address it didn't reach for a moment after a stop).
    if !committed, !page.webView.isLoading || becameDownload {
      let shown = page.webView.backForwardList.currentItem?.url ?? page.webView.url
      if heldOff[key]?.isEmpty == false {
        let said = page.webView.url?.host?.lowercased(), at = shown?.host?.lowercased()
        noteCopy("a navigation ended uncommitted: WebKit says the page is \(said == at ? "where it was" : "still at the address it didn't reach")")
      }
      if switchHeld(on: page, host: shown?.host?.lowercased()) == .back { noteCopy("list back on a page whose navigation to a site held paused didn't happen") }
    }
    if !committed, page.webView.isLoading, !becameDownload, heldOff[key]?.isEmpty == false {
      noteCopy("a navigation ended uncommitted while the page still loads: held lists left as they are")
    }
    guard let ids = listsOffForNavigation[key] else { return }
    if committed { listsOffForNavigation[key] = nil; return }
    let loadingHost = page.webView.isLoading && !becameDownload ? page.webView.url?.host?.lowercased() : nil
    let stillPaused = ids.filter { id in loadingHost.map { Self.site($0, isIn: pausing[id] ?? []) } ?? false }
    listsOffForNavigation[key] = stillPaused.isEmpty ? nil : stillPaused
    let back = ids.subtracting(stillPaused).filter { loaded[$0] != nil }
    guard !back.isEmpty else { return }
    let given = listCopies.give(to: page.webView.configuration.userContentController, ids: back)
    noteCopy("list back on a page whose navigation to a paused site didn't happen: \(given)")
  }

  /// The sites a rule pauses its extension on: a strict site pause (`WebKitSitePauses.sitePause`), of pages or of pages
  /// and frames. A look-alike (one path of a site, some initiators, one tab) pauses nothing: WebKit's compile of it is
  /// exact, and until it lands the pages keep the list they have.
  nonisolated static func pausedSites(_ rule: [String: Any]) -> [String] {
    WebKitSitePauses.sitePause(rule)?.sites ?? []
  }

  /// Whether `host` is one of `sites` or under one (as `requestDomains` matches).
  nonisolated static func site(_ host: String, isIn sites: [String]) -> Bool {
    sites.contains { host == $0 || host.hasSuffix("." + $0) }
  }

  // MARK: Site pauses Dew applies itself

  /// The file with the sites Dew holds paused for extension `id` (`heldPauses`): beside its clones, not in one (a clone
  /// goes when the extension is turned off; WebKit's rules, which never had these pauses, stay), until its data goes.
  func heldPausesFile(_ id: String) -> URL { cloneRoot.appending(path: Self.heldPausesPrefix + id) }
  static let heldPausesPrefix = ".dew-held-pauses-"
  /// The file with extension `id`'s held pauses compiled into its dynamic rules (`compiledPauses`), by `key`.
  func compiledPausesFile(_ id: String) -> URL { cloneRoot.appending(path: Self.compiledPausesPrefix + id) }
  static let compiledPausesPrefix = ".dew-compiled-pauses-"

  nonisolated static func readHeldPauses(_ file: URL) -> [String]? {
    (try? Data(contentsOf: file)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String] }
  }

  /// Dew's records of what WebKit holds for extension `id` (beside its clones: they go with its WebKit data, not its clone,
  /// which goes when it's turned off): what the last apply left (`relayAppliedFileName`), and what its list depends on
  /// (`WebKitListReuse`).
  func appliedFile(_ id: String) -> URL { cloneRoot.appending(path: Self.relayAppliedFileName + "-" + id) }
  func reuseFile(_ id: String) -> URL { cloneRoot.appending(path: WebKitListReuse.fileName + "-" + id) }

  /// What an extension's compiled list is made from, for its list from before a pause kept over a load: its clone and
  /// WebKit.
  nonisolated static func beforePauseStamp(_ clone: URL) -> String {
    webKitVersion + "|" + ((try? String(contentsOf: clone.appending(path: WebKitExtensionClone.stampFileName), encoding: .utf8)) ?? "")
  }

  /// The records of the extensions `matches` names (held pauses, applied state, list inputs) go with their WebKit data.

  private func removeRecords(where matches: (String) -> Bool) {
    listCopies.removeFiles(where: matches)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: cloneRoot.path)) ?? []
    let prefixes = [Self.heldPausesPrefix, Self.compiledPausesPrefix, Self.relayAppliedFileName + "-", WebKitListReuse.fileName + "-"]
    for name in names {
      guard let prefix = prefixes.first(where: { name.hasPrefix($0) }), matches(String(name.dropFirst(prefix.count))) else { continue }
      try? FileManager.default.removeItem(at: cloneRoot.appending(path: name))
    }
  }

  /// The state about to go to extension `id`'s relay without the pauses Dew holds (`holdPauses`), and those held. Only
  /// where the copies work (Dew puts a list back on a page from its copy), and only for a state that has one: the static
  /// rulesets' priorities are read for it, off the main thread, once a load.
  private func holdPauses(_ id: String, in state: [String: Any], clone: URL) async -> [String: Any] {
    // An allow of a site's pages and frames as two rules, its frames' as WebKit scopes it like Chrome (`splitFrameAllows`).
    var state = state
    for key in ["dynamicRules", "sessionRules"] {
      if let rules = state[key] as? [[String: Any]] { state[key] = WebKitSitePauses.splitFrameAllows(rules) }
    }
    let dynamic = state["dynamicRules"] as? [[String: Any]] ?? [], session = state["sessionRules"] as? [[String: Any]] ?? []
    guard WebKitRuleListCopies.available, (dynamic + session).contains(where: { WebKitSitePauses.sitePause($0).map { !$0.frames } ?? false }),
          let entry = loaded[id] else {
      noteSent(id, dynamic: dynamic, session: session, compiledIn: [:])
      setHeld(id, [])
      return state
    }
    let resources = ((entry.context.webExtension.manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]]) ?? []
    let enabled = Set(state["enabledRulesets"] as? [String] ?? [])
    var staticTop = 0
    for resource in resources {
      guard let rulesetID = resource["id"] as? String, enabled.contains(rulesetID), let path = resource["path"] as? String else { continue }
      let key = clone.path + "|" + rulesetID
      if let top = staticTops[key] {
        staticTop = max(staticTop, top)
        continue
      }
      let file = clone.appending(path: path)
      let top = await Task.detached(priority: .userInitiated) { WebKitSitePauses.staticTopPriority(file) }.value
      staticTops[key] = top
      staticTop = max(staticTop, top)
    }
    // What WebKit has of each kind, to tell a kind that compiles anyway (its held pauses go in with it).
    let applied = (try? JSONSerialization.jsonObject(with: Data(contentsOf: appliedFile(id)))) as? [String: Any]
    let sent = sentRuleHashes[id] ?? [
      "dynamic": applied?["webkit"] as? String == Self.webKitVersion ? applied?["hash"] as? String ?? "" : "",
      "session": Self.rulesHash([]),
    ]
    // Only once WebKit applied a state of it this load: Dew keeps a pause's list from before it from WebKit's applied one.
    let kept = WebKitSitePauses.hold(dynamic: dynamic, session: session, staticTop: staticTop, foldsIn: appliedAllows[id] != nil,
                                     compiledIn: compiledPauses[id] ?? [:]) { kind, rules in
      sent[kind] != Self.rulesHash(rules)
    }
    if state["dynamicRules"] != nil { state["dynamicRules"] = kept.dynamic }
    if state["sessionRules"] != nil { state["sessionRules"] = kept.session }
    noteSent(id, dynamic: kept.dynamic, session: kept.session, compiledIn: kept.compiledIn)
    setHeld(id, kept.sites)
    return state
  }

  /// The rules going to extension `id`'s relay (`sentRuleHashes`), and its held pauses compiled in with them: a change
  /// logged, its dynamic ones kept for the next launch.
  private func noteSent(_ id: String, dynamic: [[String: Any]], session: [[String: Any]], compiledIn: [String: Set<String>]) {
    sentRuleHashes[id] = ["dynamic": Self.rulesHash(dynamic), "session": Self.rulesHash(session)]
    let before = compiledPauses[id] ?? [:]
    guard before != compiledIn else { return }
    compiledPauses[id] = compiledIn.isEmpty ? nil : compiledIn
    let count = { (pauses: [String: Set<String>]) in pauses.values.reduce(0) { $0 + $1.count } }
    noteCopy(Self.stamp() + "\(id) held pauses compiled in: \(count(compiledIn)) (was \(count(before)))")
    guard before["dynamic"] != compiledIn["dynamic"] else { return }
    let file = compiledPausesFile(id)
    let data = (compiledIn["dynamic"]?.isEmpty ?? true) ? nil : try? JSONSerialization.data(withJSONObject: compiledIn["dynamic"]!.sorted())
    Task.detached(priority: .utility) {
      if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
    }
  }

  /// The sites of extension `id`'s held pauses compiled into WebKit's list.
  func compiledPauseSites(_ id: String) -> [String] {
    Array(Set((compiledPauses[id] ?? [:]).values.flatMap { $0 }.flatMap { key in
      ((try? JSONSerialization.jsonObject(with: Data(key.utf8))) as? [String: Any]).map(Self.pausedSites) ?? []
    })).sorted()
  }

  /// Extension `id` now holds `sites` paused: its list off the open pages on a site newly held, back on (its copy) those on
  /// a site no longer held, at once; kept for the next launch.
  private func setHeld(_ id: String, _ sites: [String]) {
    let before = heldPauses[id] ?? []
    guard Set(before) != Set(sites) else { return retakeHeld(id) }
    heldPauses[id] = sites.isEmpty ? nil : sites
    if loaded[id] != nil {
      let file = heldPausesFile(id)
      let data = sites.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: sites)
      Task.detached(priority: .utility) {
        if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
      }
    }
    var off = 0, back = 0
    for page in pages { switch switchHeld(on: page, host: page.webView.url?.host?.lowercased(), only: id) { case .off: off += 1; case .back: back += 1; case .none: break } }
    noteCopy(Self.stamp() + "\(id) holds \(sites.count) site pause(s) (was \(before.count)): its list off \(off) open pages, back on \(back)")
    watchHeld(id)
  }

  enum HeldSwitch { case off, back }

  /// `page`'s top now on `host`: each extension's list off it when the extension holds that site paused, back on (its
  /// copy) when the page had it off for a held pause and the site isn't one (nor one its compile is pausing). `only`: that
  /// extension alone. What happened for `only`.
  @discardableResult
  private func switchHeld(on page: WebKitBrowserHandle, host: String?, only: String? = nil) -> HeldSwitch? {
    let key = ObjectIdentifier(page)
    var result: HeldSwitch?
    let ids = only.map { [$0] } ?? Array(Set(heldPauses.keys).union(heldOff[key] ?? []))
    for id in ids {
      guard let entry = loaded[id], !page.profile.isIncognito || entry.source.incognito else { continue }
      let controller = page.webView.configuration.userContentController
      if let host, Self.site(host, isIn: heldPauses[id] ?? []) {
        _ = controller.perform(WebKitRuleListCopies.removeSelector, with: id)
        if heldOff[key, default: []].insert(id).inserted {
          result = .off
          // Its copy made now when there's none, so the list goes back at once when the pause ends (`putBack`).
          if listCopies.copies[id] == nil { refreshCopy(id) }
        }
      } else if heldOff[key]?.remove(id) != nil {
        if heldOff[key]?.isEmpty == true { heldOff[key] = nil }
        // A site its compile is pausing keeps it off (that pause's own switch).
        if let host, Self.site(host, isIn: pausing[id] ?? []) { continue }
        putBack(id, on: controller, page: page)
        result = .back
      }
    }
    return result
  }

  /// Extension `id`'s list back on `page` from its copy, made first when there's none yet: not from a list from before a
  /// mend (`mayCopy`), and not onto a page whose site was paused again meanwhile.
  private func putBack(_ id: String, on controller: WKUserContentController, page: WebKitBrowserHandle) {
    if listCopies.copies[id] != nil { listCopies.give(to: controller, ids: [id]); return }
    guard let storage = storageFolder, let entry = loaded[id] else { return }
    noteCopy(Self.stamp() + "\(id) no copy to put back: made from its file first")
    let file = storage.appendingPathComponent(id, isDirectory: true).appendingPathComponent(WebKitRuleListCopies.fileName)
    let context = entry.context
    Task { @MainActor [weak self, weak controller, weak page] in
      guard let self, await self.mayCopy(id), await self.listCopies.refresh(id, from: file, baseURL: context.baseURL),
            self.loaded[id]?.context === context, let controller, let page else { return }
      if let host = page.webView.url?.host?.lowercased(), Self.site(host, isIn: self.heldPauses[id] ?? []) { return }
      self.listCopies.give(to: controller, ids: [id])
    }
  }

  /// Extension `id`'s list off again on the pages whose top is on a site it holds paused: a compile of it landed (WebKit
  /// put its list back on every page), or a state went out.
  private func retakeHeld(_ id: String) {
    guard let sites = heldPauses[id], !sites.isEmpty, let entry = loaded[id] else { return }
    var count = 0
    for page in pages where !page.profile.isIncognito || entry.source.incognito {
      guard let host = page.webView.url?.host?.lowercased(), Self.site(host, isIn: sites) else { continue }
      _ = page.webView.configuration.userContentController.perform(WebKitRuleListCopies.removeSelector, with: id)
      heldOff[ObjectIdentifier(page), default: []].insert(id)
      count += 1
    }
    if count > 0 { noteCopy(Self.stamp() + "\(id) list off again on \(count) page(s) of sites it holds paused") }
  }

  /// The times an extension's list acted on a page of a site it holds paused, each taking it off that page again (a
  /// test's look), and the list names seen acting that name no extension (logged once each).
  private(set) var heldListActs = 0
  /// When each extension loaded holding pauses from before its load (a test's look).
  private(set) var heldLoadedAt: [String: Date] = [:]
  private var otherListNames: Set<String> = []

  /// Whether WebKit's list actions are kept in `listActions` (a test turns it on; off, nothing is kept).
  var recordsListActions = false
  /// The list actions WebKit reported while `recordsListActions`, newest last (at most 500): the list, the request's
  /// address and what the list did to it (`blockedLoad`, `redirected` and the like).
  private(set) var listActions: [(list: String, url: URL, did: [String])] = []

  /// What a list action WebKit reported did (its true flags), for `listActions`.
  func noteListAction(_ action: NSObject, list: String, url: URL) {
    guard recordsListActions else { return }
    let did = ["blockedLoad", "blockedCookies", "madeHTTPS", "redirected", "modifiedHeaders"].filter {
      action.responds(to: NSSelectorFromString($0)) && (action.value(forKey: $0) as? Bool) == true
    }
    listActions.append((list, url, did))
    if listActions.count > 500 { listActions.removeFirst(listActions.count - 500) }
  }

  /// A list named `identifier` acted on one of `page`'s requests (WebKit tells the page's navigation delegate): the exact
  /// word that an extension's list is on a page of a site it holds paused, after WebKit put it back. Off again at once.
  func listActed(on page: WebKitBrowserHandle, identifier: String) {
    guard !heldPauses.isEmpty, let host = page.webView.url?.host?.lowercased() else { return }
    let ids = heldPauses.keys.filter { identifier == $0 || identifier.contains($0) }
    if ids.isEmpty, otherListNames.insert(identifier).inserted, otherListNames.count <= 20 {
      noteCopy(Self.stamp() + "a list named \(identifier) acted on a page (no extension holding a pause)")
    }
    for id in ids {
      guard Self.site(host, isIn: heldPauses[id] ?? []), let entry = loaded[id], !page.profile.isIncognito || entry.source.incognito else { continue }
      _ = page.webView.configuration.userContentController.perform(WebKitRuleListCopies.removeSelector, with: id)
      heldOff[ObjectIdentifier(page), default: []].insert(id)
      heldListActs += 1
      noteCopy(Self.stamp() + "\(id) list acted on a page of a site it holds paused: off it again")
    }
  }

  /// Extension `id` just loaded holding pauses: its list off the held sites' open pages again over its load's first
  /// seconds (WebKit's add lands when its lookup of the list does, a reused list's file unwritten, so unseen by the watch).
  private func retakeAfterLoad(_ id: String, context: WKWebExtensionContext) {
    Task { @MainActor [weak self] in
      var slept = 0
      for at in [50, 150, 300, 600, 1000, 2000, 4000, 8000] {
        try? await Task.sleep(for: .milliseconds(at - slept))
        slept = at
        guard let self, self.loaded[id]?.context === context, !(self.heldPauses[id] ?? []).isEmpty else { return }
        self.retakeHeld(id)
      }
    }
  }

  /// While extension `id` holds a pause: its compiled list's folder watched, so the list comes off the held sites' pages
  /// again as a compile of it lands (WebKit writes the file, then puts the new list on every page: off again as the write
  /// is seen and twice in the next half second, ahead of the relay's word that its rules steps ended).
  private var heldWatches: [String: WebKitListFileWatch] = [:]

  private func watchHeld(_ id: String) {
    guard !(heldPauses[id] ?? []).isEmpty, let storage = storageFolder else {
      heldWatches.removeValue(forKey: id)?.cancel()
      return
    }
    guard heldWatches[id] == nil else { return }
    let folder = storage.appendingPathComponent(id, isDirectory: true)
    let watch = WebKitListFileWatch(folder: folder, file: folder.appendingPathComponent(WebKitRuleListCopies.fileName))
    heldWatches[id] = watch
    watch.onChange = { [weak self] in
      guard let self else { return }
      self.retakeHeld(id)
      Task { @MainActor [weak self] in
        for delay in [100, 400] {
          try? await Task.sleep(for: .milliseconds(delay))
          self?.retakeHeld(id)
        }
      }
    }
  }

  /// Extension `id` unloaded: its held pauses go from Dew's state (the file stays with its clone, for a load of it again).
  private func forgetHeld(_ id: String) {
    heldPauses[id] = nil
    compiledPauses[id] = nil
    sentRuleHashes[id] = nil
    heldWatches.removeValue(forKey: id)?.cancel()
    for key in Array(heldOff.keys) {
      heldOff[key]?.remove(id)
      if heldOff[key]?.isEmpty == true { heldOff[key] = nil }
    }
    staticTops = staticTops.filter { !$0.key.contains("/\(id)/") }
  }

  // MARK: Pages

  /// A WebKit page made with this host's controller (a private one too): it runs the extensions that apply to it.
  func pageOpened(_ page: WebKitBrowserHandle) {
    guard !pages.contains(where: { $0 === page }) else { return }
    pageEntries.append((WeakPage(page), Self.watch(page)))
    WebKitExtensionBridge.shared.serve(page, extensions: applicable(to: page))
  }

  /// `page` is back from being kept for Back after an engine switch: its stand-in is made again.
  func pageBack(_ page: WebKitBrowserHandle) {
    guard pages.contains(where: { $0 === page }) else { return }
    WebKitExtensionBridge.shared.serve(page, extensions: applicable(to: page))
  }

  /// `page`'s web view was replaced (freed in place, `WebKitBrowserHandle.discard`): its address and title are watched
  /// on the new one.
  func pageViewReplaced(_ page: WebKitBrowserHandle) {
    guard let index = pageEntries.firstIndex(where: { $0.page.page === page }) else { return }
    pageEntries[index].watch = Self.watch(page)
  }

  /// Its address and title, on the web view it has now: the stand-in follows them.
  private static func watch(_ page: WebKitBrowserHandle) -> [NSKeyValueObservation] {
    let changed: @MainActor () -> Void = { [weak page] in
      if let page { WebKitExtensionBridge.shared.pageChanged(page, newDocument: false) }
    }
    return [
      page.webView.observe(\.url) { _, _ in MainActor.assumeIsolated { changed() } },
      page.webView.observe(\.title) { _, _ in MainActor.assumeIsolated { changed() } },
    ]
  }

  func pageClosed(_ page: WebKitBrowserHandle) {
    pageEntries.removeAll { $0.page.page == nil || $0.page.page === page }
    listsOffForNavigation[ObjectIdentifier(page)] = nil
    heldOff[ObjectIdentifier(page)] = nil
  }

  /// The live pages made with this host's controller, in the order they opened.
  var pages: [WebKitBrowserHandle] { pageEntries.compactMap(\.page.page) }

  /// The loaded extensions `page` runs: all of them, or on a private page those allowed in incognito.
  func applicable(to page: WebKitBrowserHandle) -> [String] {
    loaded.filter { !page.profile.isIncognito || $0.value.source.incognito }.keys.sorted()
  }

  /// The clone folders this host loads or is loading (`WebKitExtensionClone.prune` keeps them).
  var clonesInUse: Set<URL> { Set(loaded.values.map(\.clone)).union(loading) }

  /// Extension `id`'s clone, while loaded here (a test's look).
  func cloneFolder(of id: String) -> URL? { loaded[id]?.clone }
}

@available(macOS 15.4, *)
extension WebKitExtensionHost: WKWebExtensionControllerDelegate {
  /// A relay's `connectNative` (only Dew's relay runs as a background here): its port, and the state it sets up.
  func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                              for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    let id = loaded.first(where: { $0.value.context === extensionContext })?.key
    guard let id, WebKitExtensionClone.hasRelay(extensionContext.webExtension.manifest),
          port.applicationIdentifier == WebKitExtensionShim.relayApplication else {
      noteRelay(Self.stamp() + "\(id ?? "unknown context") refused: no relay (\(port.applicationIdentifier ?? "-"))")
      return completionHandler(WebKitExtensionClone.Failure(description: "no relay"))
    }
    // Only the relay's port: the first while it's connected (the extension's own pages can call connectNative too).
    if let live = relays[id], !live.isDisconnected {
      noteRelay(Self.stamp() + "\(id) refused: a relay is connected")
      return completionHandler(WebKitExtensionClone.Failure(description: "the relay is connected"))
    }
    // The first port of this load, or the first since Dew started the relay; the relay itself connects again after a
    // refusal (every 2 s, then less often) and is taken after Dew's next start.
    guard relayMayConnect[id] === extensionContext else {
      noteRelay(Self.stamp() + "\(id) refused: not after a start of Dew's")
      return completionHandler(WebKitExtensionClone.Failure(description: "not after a start"))
    }
    relayMayConnect[id] = nil
    relayHeard.remove(ObjectIdentifier(port))
    noteRelay(Self.stamp() + "\(id) taken")
    relays[id] = port
    relayed[id] = nil
    relaySentDynamic[id] = nil
    sentAllows[id] = nil
    sentStates[id] = nil
    relayReads[id] = nil
    relayReadAgain.remove(id)
    port.messageHandler = { [weak self, weak port] message, _ in
      MainActor.assumeIsolated {
        if let port { self?.relayHeard.insert(ObjectIdentifier(port)) }
        guard let self, let answer = message as? [String: Any] else { return }
        // Its word every minute, which keeps WebKit from unloading it (`relaySource`): nothing to do.
        if answer["alive"] != nil { return }
        if let step = answer["progress"] as? String {
          self.noteRelay(Self.stamp() + "\(id) step \(step)")
          // Its word as it connects: no step of an apply.
          if step == "connected" { return }
          // WebKit compiles in the rules steps; the scripts step comes after them ("received" is no step: the state's arrival).
          if step == "scripts" {
            self.compiling.remove(id)
            // Its rules steps are over: a compile that landed put its list back on every page, a held pause's too.
            self.retakeHeld(id)
          } else if step != "received" {
            self.compiling.insert(id)
          }
          return
        }
        if (answer["report"] as? [String: Any])?["superseded"] as? Bool != true {
          self.compiling.remove(id)
          // Its first apply ended: no longer an install's (`firstInstalls`).
          self.firstInstalls.remove(id)
          // The state this answer is for, by its number, and every older one: answered. Whether a newer one still waits:
          // an answer that names no state Dew still has (one from before a relaunch, say) is taken as one that does.
          let seq = answer["seq"] as? Int ?? (answer["report"] as? [String: Any])?["seq"] as? Int
          let answered = seq.flatMap { seq in self.sentStates[id]?.first { $0.seq == seq }?.allows }
          if let seq { self.sentStates[id]?.removeAll { $0.seq <= seq } }
          let newest = answered != nil && self.sentStates[id]?.isEmpty != false
          self.pausing[id] = nil
          self.resuming[id] = nil
          if answer["applied"] as? Bool == true, let answered {
            self.appliedAllows[id] = answered
            // No site pause in force, nor in a state on its way: the list kept from before them goes (the next pause
            // keeps a fresh one).
            if newest, self.sentAllows[id]?.isEmpty ?? true {
              self.listCopies.dropBeforePause(id)
            }
          }
          // A newer state waits: its pauses and resumes again, against the state just applied (WebKit's landing put that
          // state's list on the pages: a site the newer one pauses has it again, one it resumes lost the list from before).
          if !newest { self.notePauses(id, again: true) }
          if answer["applied"] as? Bool == true { self.reloadAfterMend.remove(id) }
          self.refreshCopy(id, landed: true)
          self.retakeHeld(id)
        }
        self.relayAnswers[id] = answer
        self.relayAnswerHistory[id, default: []].append(answer)
        if self.relayAnswerHistory[id, default: []].count > 200 { self.relayAnswerHistory[id]?.removeFirst() }
        self.relayAnswered(id, applied: answer["applied"] as? Bool == true, answer: answer)
        let refusals = (answer["report"] as? [String: Any])?["refusals"] as? [[String: Any]] ?? []
        if refusals.contains(where: { ($0["reason"] as? String).map(Self.isBrokenStore) == true }) {
          self.mendRulesStore(id)
        }
      }
    }
    port.disconnectHandler = { [weak self, weak port] error in
      MainActor.assumeIsolated {
        self?.noteRelay(Self.stamp() + "\(id) disconnected\(error.map { ": \($0)" } ?? "")")
        guard let self, let port, self.relays[id] === port else { return }
        self.relays[id] = nil
        self.relayed[id] = nil
        self.compiling.remove(id)
        self.pausing[id] = nil
        self.resuming[id] = nil
        self.sentAllows[id] = nil
        self.sentStates[id] = nil
        // Its background gone (its process ended, or WebKit unloaded it): started again while the extension is loaded (it
        // finds what WebKit already has, and applies the rest).
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .seconds(2))
          self?.wakeRelay(id)
        }
      }
    }
    completionHandler(nil)
    relayState(id)
  }
}

