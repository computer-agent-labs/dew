import CryptoKit
import Foundation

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

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  /// The clone of `folder` (extension `id`, `version`), made if it isn't there or is from another folder or shim.
  static func make(from folder: URL, id: String, version: String, root: URL) throws -> URL {
    let fm = FileManager.default
    let target = root.appending(path: "\(id)/\(version)", directoryHint: .isDirectory)
    let shim = SHA256.hash(data: Data(WebKitExtensionShim.source.utf8)).map { String(format: "%02x", $0) }.joined()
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
    manifest = rewritten(manifest)
    let out = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    // Written as new files (`atomic`: a file of the same name in Chromium's folder is a hard link here, and writing into
    // it would change Chromium's).
    try out.write(to: target.appending(path: "manifest.json"), options: .atomic)
    try Data(WebKitExtensionShim.source.utf8).write(to: target.appending(path: WebKitExtensionShim.fileName), options: .atomic)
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

  /// The manifest WebKit loads: no background, Dew's shim first in each content-script entry of the extension's world (a
  /// `MAIN`-world entry is the page's and gets none).
  static func rewritten(_ manifest: [String: Any]) -> [String: Any] {
    var manifest = manifest
    manifest.removeValue(forKey: "background")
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
