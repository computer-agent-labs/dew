import CryptoKit
import DewCore
import Foundation
import WebKit

/// The copy WebKit loads of a Chromium extension's folder when the extension is one extension, Chromium's (the C series):
/// the same files (hard links to Chromium's), and its manifest with no background (Chromium's copy runs it) and Dew's shim
/// (`WebKitExtensionShim`) first in each content-script list of the extension's own world. Its id, its pages' addresses,
/// its locales and its static rules are the same as Chromium's; only the page side runs in WebKit.
///
/// Made again whenever Chromium's folder or the shim changes (`.dew-clone` says from what), under Dew's caches; nothing in
/// it is the person's data. A clone no host loads goes at the next sync (`prune`): its hard links would keep the files of
/// a version Chromium removed.
enum WebKitExtensionClone {
  /// The clones' folder for the Dew data folder `dataRoot`: Dew's caches, apart from anything WebKit keeps, one per data
  /// folder (two copies of Dew with one bundle id, a dev copy or a test run beside another, never prune each other's).
  static func root(dataRoot: String) -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    let key = SHA256.hash(data: Data(dataRoot.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    return caches.appending(path: (Bundle.main.bundleIdentifier ?? "Dew") + "/webkit-extension-clones/\(key)", directoryHint: .isDirectory)
  }

  /// The clones of one Chromium profile's extensions (`profileKey`, `WebKitBrowserEngine.extensionProfileKey`) under
  /// `root(dataRoot:)`: each profile's own, as each has its own Chromium copy of an extension (its own folder) and its own
  /// static rules turned off (`applyDisabledRules`).
  static func root(dataRoot: String, profileKey: String) -> URL {
    let name = profileKey.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : "-" }.joined()
    return root(dataRoot: dataRoot).appending(path: profilePrefix + name, directoryHint: .isDirectory)
  }

  static let profilePrefix = "profile-"

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  /// The clone of `folder` (extension `id`, `version`), made if it isn't there or is from another folder or shim.
  static func make(from folder: URL, id: String, version: String, root: URL) async throws -> URL {
    let fm = FileManager.default
    let target = root.appending(path: "\(id)/\(version)", directoryHint: .isDirectory)
    let shim = SHA256.hash(data: Data((WebKitExtensionShim.source + WebKitExtensionShim.relaySource).utf8))
      .map { String(format: "%02x", $0) }.joined()
    let stamp = "\(folder.standardizedFileURL.path)|\(shim)"
    let stampURL = target.appending(path: ".dew-clone")
    if (try? String(contentsOf: stampURL, encoding: .utf8)) == stamp, fm.fileExists(atPath: target.appending(path: "manifest.json").path) {
      return target
    }
    try? fm.removeItem(at: target)
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    let manifestURL = folder.appending(path: "manifest.json")
    guard let data = try? Data(contentsOf: manifestURL),
          var manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      throw Failure(description: "the extension's manifest can't be read")
    }
    for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where item.lastPathComponent != "manifest.json" {
      try mirror(item, to: target.appending(path: item.lastPathComponent))
    }
    // Its static rules as WebKit should read them (a regex beside a site list, which WebKit would read on every site).
    for path in rulesetPaths(manifest).values { await guardRules(at: target.appending(path: path)) }
    manifest = rewritten(manifest)
    let out = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    // Written as new files (`atomic`: a file of the same name in Chromium's folder is a hard link here, and writing into
    // it would change Chromium's).
    try out.write(to: target.appending(path: "manifest.json"), options: .atomic)
    try Data(WebKitExtensionShim.source.utf8).write(to: target.appending(path: WebKitExtensionShim.fileName), options: .atomic)
    if hasRelay(manifest) {
      try Data(WebKitExtensionShim.relaySource.utf8).write(to: target.appending(path: WebKitExtensionShim.relayFileName), options: .atomic)
    }
    try Data(stamp.utf8).write(to: stampURL, options: .atomic)
    return target
  }

  /// Removes every clone under `root` but those in `keeping`: each moved aside at once (a clone made again right after
  /// starts afresh), then deleted off the main thread.
  static func prune(keeping: Set<URL>, root: URL) {
    let fm = FileManager.default
    let kept = Set(keeping.map { $0.standardizedFileURL.path })
    guard let ids = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
    var gone: [URL] = []
    for idFolder in ids where !idFolder.lastPathComponent.hasPrefix(".") {
      let versions = (try? fm.contentsOfDirectory(at: idFolder, includingPropertiesForKeys: nil)) ?? []
      for version in versions where !kept.contains(version.standardizedFileURL.path) {
        let aside = root.appending(path: ".gone-\(UUID().uuidString)", directoryHint: .isDirectory)
        if (try? fm.moveItem(at: version, to: aside)) != nil { gone.append(aside) }
      }
      if ((try? fm.contentsOfDirectory(atPath: idFolder.path)) ?? []).isEmpty { try? fm.removeItem(at: idFolder) }
    }
    // What an earlier prune moved aside and didn't finish.
    gone += ids.filter { $0.lastPathComponent.hasPrefix(".gone-") }
    guard !gone.isEmpty else { return }
    Task.detached(priority: .utility) {
      for folder in gone { try? FileManager.default.removeItem(at: folder) }
    }
  }

  /// `prune` in each profile's folder under `base` (`root(dataRoot:)`), keeping `keeping` (every host's clones): a
  /// profile with no host loses all of its. Anything else there (a clone from before clones were per profile) goes.
  static func pruneProfiles(keeping: Set<URL>, base: URL) {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }
    var gone: [URL] = []
    for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
      if entry.lastPathComponent.hasPrefix(profilePrefix) {
        prune(keeping: keeping, root: entry)
      } else {
        let aside = base.appending(path: ".gone-\(UUID().uuidString)", directoryHint: .isDirectory)
        if (try? fm.moveItem(at: entry, to: aside)) != nil { gone.append(aside) }
      }
    }
    gone += entries.filter { $0.lastPathComponent.hasPrefix(".gone-") }
    guard !gone.isEmpty else { return }
    Task.detached(priority: .utility) {
      for folder in gone { try? FileManager.default.removeItem(at: folder) }
    }
  }

  /// `item` at `destination`: a folder made again, each file a hard link to Chromium's (no space taken; WebKit reads an
  /// extension's files only from inside its folder, so a symbolic link out of it isn't followed), or a copy where a hard
  /// link can't be made (another volume).
  static func mirror(_ item: URL, to destination: URL) throws {
    let fm = FileManager.default
    var isFolder: ObjCBool = false
    guard fm.fileExists(atPath: item.path, isDirectory: &isFolder) else { return }
    if isFolder.boolValue {
      try fm.createDirectory(at: destination, withIntermediateDirectories: true)
      for child in try fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
        try mirror(child, to: destination.appending(path: child.lastPathComponent))
      }
    } else if (try? fm.linkItem(at: item, to: destination)) == nil {
      try fm.copyItem(at: item, to: destination)
    }
  }

  /// The clone's own record of the static rules it leaves out (`disabledRules`), by ruleset id.
  static let disabledRulesFileName = ".dew-disabled-rules"

  /// Leaves out of `clone`'s static ruleset files the rules Chromium's copy turned off (`updateStaticRules`:
  /// `disabled`, rule ids by ruleset id), from Chromium's files in `original`. WebKit has no call to turn a static rule
  /// off, so its copy of the ruleset goes without them: a ruleset with rules left out is a file of its own (written new,
  /// never into the hard link to Chromium's), and one with none again is the hard link again. Returns the ids of the
  /// rulesets whose file changed, for WebKit to read again (turned off and on: `WebKitExtensionShim.relaySource`).
  static func applyDisabledRules(_ disabled: [String: Set<Int>], clone: URL, original: URL) async throws -> [String] {
    let fm = FileManager.default
    let recordURL = clone.appending(path: disabledRulesFileName)
    let before = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: recordURL))) as? [String: [Int]] ?? [:])
      .mapValues(Set.init)
    let wanted = disabled.filter { !$0.value.isEmpty }
    guard before != wanted else { return [] }
    guard let data = try? Data(contentsOf: clone.appending(path: "manifest.json")),
          let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      throw Failure(description: "the clone's manifest can't be read")
    }
    let paths = rulesetPaths(manifest)
    var changed: [String] = []
    var applied: [String: [Int]] = [:]
    for id in Set(before.keys).union(wanted.keys).sorted() {
      guard let path = paths[id] else { continue }
      let rules = wanted[id] ?? []
      if !rules.isEmpty { applied[id] = rules.sorted() }
      guard before[id] ?? [] != rules else { continue }
      let source = original.appending(path: path)
      let target = clone.appending(path: path)
      if rules.isEmpty {
        try? fm.removeItem(at: target)
        try mirror(source, to: target)
        await guardRules(at: target)
      } else {
        guard let all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: source))) as? [Any] else {
          throw Failure(description: "the ruleset \(id) can't be read")
        }
        let kept = all.filter { rule in
          guard let ruleID = (rule as? [String: Any])?["id"] as? Int else { return true }
          return !rules.contains(ruleID)
        }
        // `atomic`: a new file in the hard link's place, so Chromium's file is untouched.
        try JSONSerialization.data(withJSONObject: kept).write(to: target, options: .atomic)
        await guardRules(at: target)
      }
      changed.append(id)
    }
    try JSONSerialization.data(withJSONObject: applied, options: .sortedKeys).write(to: recordURL, options: .atomic)
    return changed
  }

  /// Each static ruleset's file, by the ruleset's id.
  static func rulesetPaths(_ manifest: [String: Any]) -> [String: String] {
    let resources = ((manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]]) ?? []
    var paths: [String: String] = [:]
    for resource in resources {
      if let id = resource["id"] as? String, let path = resource["path"] as? String { paths[id] = path }
    }
    return paths
  }

  /// The clone's rule file at `target` as WebKit should read it (`WebKitRuleGuard`): written in the hard link's place
  /// (`atomic`, so Chromium's file is untouched) when a rule changes. Each regex it folded is asked of WebKit first: a
  /// static rule with a regex WebKit can't take is dropped without a word (its ruleset still compiles), so one it refuses
  /// goes the next way instead. A backstop against refusals only: the fold's shape is what keeps it right.
  static func guardRules(at target: URL) async {
    guard let data = try? Data(contentsOf: target), var outcome = WebKitRuleGuard.guarded(data) else { return }
    let refused = await regexesWebKitRefuses(outcome.regexes)
    if !refused.isEmpty {
      guard let again = WebKitRuleGuard.guarded(data, unsupported: refused) else { return }
      outcome = again
    }
    try? outcome.data.write(to: target, options: .atomic)
  }

  /// The regexes WebKit's rule compiler refuses, compiled as a throwaway list in a temporary store: all at once, then one
  /// by one only when that fails. It answers as `isRegexSupported` does (both refuse `a|b` and `{8,15}`, both take a
  /// one-site fold and a backreference, on macOS 15, 26 and 27).
  @MainActor static func regexesWebKitRefuses(_ regexes: [String]) async -> Set<String> {
    let unique = Array(Set(regexes))
    guard !unique.isEmpty else { return [] }
    let folder = FileManager.default.temporaryDirectory.appending(path: "dew-regex-check-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
          let store = WKContentRuleListStore(url: folder) else { return [] }
    func compiles(_ list: [String]) async -> Bool {
      let rules = list.map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] }
      guard let json = try? JSONSerialization.data(withJSONObject: rules), let text = String(data: json, encoding: .utf8) else { return false }
      return await withCheckedContinuation { done in
        store.compileContentRuleList(forIdentifier: "check", encodedContentRuleList: text) { list, _ in done.resume(returning: list != nil) }
      }
    }
    if await compiles(unique) { return [] }
    var refused: Set<String> = []
    for regex in unique where !(await compiles([regex])) { refused.insert(regex) }
    return refused
  }

  /// What an extension needs for its WebKit copy to get the relay: rules or content scripts it can set up at run time.
  static let relayPermissions: Set<String> = ["declarativeNetRequest", "declarativeNetRequestWithHostAccess", "scripting"]

  /// Permissions the WebKit copy never uses: an extension's webRequest listeners run in its Chromium copy.
  static let unusedPermissions: Set<String> = ["webRequest", "webRequestBlocking", "webRequestAuthProvider"]

  /// Whether the manifest WebKit loads (`rewritten`) has the relay as its background.
  static func hasRelay(_ manifest: [String: Any]) -> Bool {
    (manifest["background"] as? [String: Any])?["service_worker"] as? String == WebKitExtensionShim.relayFileName
  }

  /// The manifest WebKit loads: no background of the extension's own (Dew's relay instead for one with
  /// `relayPermissions`), Dew's shim first in each content-script entry of the extension's world (a `MAIN`-world entry is
  /// the page's and gets none).
  static func rewritten(_ manifest: [String: Any]) -> [String: Any] {
    var manifest = manifest
    manifest.removeValue(forKey: "background")
    // No webRequest: the copy's background is Dew's relay or none (the extension's own listeners run in its Chromium
    // copy), and WebKit reports an error for a non-persistent background that asks for it.
    let permissions = (manifest["permissions"] as? [String] ?? []).filter { !unusedPermissions.contains($0) }
    if manifest["permissions"] != nil { manifest["permissions"] = permissions }
    // An extension that can set up rules or content scripts at run time: Dew's relay as its background, which sets up
    // here what its Chromium copy did (`WebKitExtensionShim.relaySource`), over a native port.
    if !Set(permissions).isDisjoint(with: relayPermissions) {
      manifest["background"] = ["service_worker": WebKitExtensionShim.relayFileName]
      // Its native port, and storage for what it keeps (rules WebKit refused): the WebKit copy's own storage, which
      // nothing else uses (the extension's content scripts use its Chromium copy's).
      manifest["permissions"] = permissions + ["nativeMessaging", "storage"].filter { !permissions.contains($0) }
    }
    if let entries = manifest["content_scripts"] as? [[String: Any]] {
      manifest["content_scripts"] = entries.map { entry -> [String: Any] in
        var entry = entry
        guard (entry["world"] as? String)?.uppercased() != "MAIN", var scripts = entry["js"] as? [String], !scripts.isEmpty else {
          return entry
        }
        scripts.removeAll { $0 == WebKitExtensionShim.fileName }
        scripts.insert(WebKitExtensionShim.fileName, at: 0)
        entry["js"] = scripts
        return entry
      }
    }
    return manifest
  }
}
