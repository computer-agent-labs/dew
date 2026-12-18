import Foundation
import WebKit

/// Copies of each extension's last compiled rule list, for the WebKit pages WebKit gives none: a page made while any
/// extension's rules compile (macOS 26 and later: from about a second into the compile until it lands, WebKit gives a new
/// page no extension's list, the compiling one's or any other's) and every page made after an extension's compile landed
/// (macOS 15: WebKit gives only the pages open then). Pages already open keep WebKit's own lists.
///
/// WebKit keeps an extension's compiled list as one file in its controller's storage,
/// `<storage>/<the context's uniqueIdentifier>/DeclarativeNetRequestContentRuleList.data`; copied into a folder of Dew's
/// as `ContentRuleList-<uniqueIdentifier>`, a `WKContentRuleListStore` opens it. A copy goes on a page under the
/// extension's own identifier, as WebKit adds the list (`_addContentRuleList:extensionBaseURL:`, with the extension's
/// base URL for redirects to its own files): WebKit's next add of that extension's list replaces it and its unload takes
/// it off, so Dew never takes a copy off itself (taking it off by identifier takes WebKit's list off too). A file that
/// isn't there or doesn't open, or a WebKit without the call, gives no copy: the page gets what WebKit gives it.
@available(macOS 15.4, *)
@MainActor
final class WebKitRuleListCopies {
  struct Copy {
    let list: WKContentRuleList
    let baseURL: URL
    /// The copied file's change date (a copy is made again only when WebKit's file changed).
    let modified: Date
  }

  /// Each extension's copy, by its id (the context's uniqueIdentifier).
  private(set) var copies: [String: Copy] = [:]
  private let folder: URL

  /// WebKit's file name for an extension's compiled list, in its folder of the controller's storage.
  nonisolated static let fileName = "DeclarativeNetRequestContentRuleList.data"
  /// How WebKit adds an extension's list to a page's content controller, with the extension's base URL.
  nonisolated static let addSelector = NSSelectorFromString("_addContentRuleList:extensionBaseURL:")
  /// How a page's content controller takes a list off by identifier.
  nonisolated static let removeSelector = NSSelectorFromString("_removeUserContentFilter:")

  /// On macOS 15 WebKit gives no page made after a compile landed that extension's list: every new page gets the copies.
  /// Later, only a page made while an extension's rules compile.
  nonisolated static var givesEveryNewPage: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 }

  /// Whether this WebKit has the content controller's calls a copy needs.
  nonisolated static var available: Bool {
    WKUserContentController.instancesRespond(to: addSelector) && WKUserContentController.instancesRespond(to: removeSelector)
  }

  init(folder: URL) {
    self.folder = folder
  }

  /// A host's copies' folder in its profile's clone folder: a dot first, as the host's other records there, so the clone
  /// prune (`WebKitExtensionClone.prune`, after each sync) doesn't take it for an extension's clones.
  nonisolated static func folderName(_ identifier: UUID) -> String { ".dew-rule-list-copies-\(identifier.uuidString)" }

  /// Extension `id`'s copy, made again from WebKit's file `file` when that changed since the last copy (an extension
  /// loaded, a compile landed). The old copy stays when the file isn't there or doesn't open.
  @discardableResult
  func refresh(_ id: String, from file: URL, baseURL: URL) async -> Bool {
    guard Self.available else { return false }
    guard let modified = await Self.modificationDate(file) else { return false }
    if let copy = copies[id], copy.modified == modified { return true }
    guard let list = await Self.open(file, id: id, in: folder) else { return false }
    copies[id] = Copy(list: list, baseURL: baseURL, modified: modified)
    return true
  }

  /// Extension `id` unloaded (uninstalled or turned off): its copy and its list from before a pause go from memory, and
  /// its copy from disk (WebKit's unload takes them off the pages that have them). Its list from before a pause stays on
  /// disk for its next load (`restoreBeforePause`) while WebKit's list has pauses compiled in; its data's removal
  /// (`removeFiles`) takes it.
  func forget(_ id: String) {
    generation += 1
    copies[id] = nil
    beforePause[id] = nil
    remove(folder.appendingPathComponent("ContentRuleList-\(id)"))
  }

  /// The copies and the lists from before a pause of the extensions `matches` names, from memory and disk (their WebKit data went,
  /// one uninstalled while Dew was closed included: nothing unloads it).
  func removeFiles(where matches: (String) -> Bool) {
    // Gone from memory too (an unloaded one has nothing there): a later refresh writes its file again. Only then is a
    // keep under way dropped (a sync's call that matches nothing in memory leaves other extensions' keeps alone).
    let inMemory = copies.keys.filter(matches) + beforePause.keys.filter(matches)
    if !inMemory.isEmpty {
      generation += 1
      for id in inMemory { copies[id] = nil; beforePause[id] = nil }
    }
    for place in [folder, beforePauseFolder] {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []
      for name in names where name.hasPrefix("ContentRuleList-") {
        let id = String(name.dropFirst("ContentRuleList-".count)).replacingOccurrences(of: ".stamp", with: "")
        if matches(id) { remove(place.appendingPathComponent(name)) }
      }
    }
  }

  /// Whether extension `id` has a copy or a list from before a pause on disk.
  func hasFiles(_ id: String) -> Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: folder.appendingPathComponent("ContentRuleList-\(id)").path)
      || fm.fileExists(atPath: beforePauseFolder.appendingPathComponent("ContentRuleList-\(id)").path) || fm.fileExists(atPath: stampFile(id).path)
  }

  /// Every copy goes, from memory and disk (its profile's extension data was removed).
  func removeAll() {
    generation += 1
    copies = [:]
    beforePause = [:]
    remove(folder)
  }

  private var beforePauseFolder: URL { folder.appendingPathComponent("before-pause", isDirectory: true) }

  private func remove(_ item: URL) {
    try? FileManager.default.removeItem(at: item)
  }

  /// Each extension's list as it was before the site pauses it has in force: kept from WebKit's file at its first pause
  /// (in a folder of its own, so a refreshed copy never replaces it), for the sites it resumes.
  private var beforePause: [String: Copy] = [:]

  /// Counted up by every `forget` and `removeAll`: a keep that awaited across one is dropped.
  private var generation = 0

  /// Keeps extension `id`'s list from `file` as its list before a pause, unless one is kept already, and only while
  /// `stillWanted` (its load is the one that paused): an extension unloaded, or its profile's data removed, while the
  /// file was read leaves nothing kept behind, in memory or on disk.
  /// `stamp`: what the list was compiled from (the clone and WebKit), kept beside it: a later load takes the list back only
  /// for the same (`restoreBeforePause`).
  func keepBeforePause(_ id: String, from file: URL, baseURL: URL, stamp: String, stillWanted: @MainActor () -> Bool = { true }) async {
    let started = generation
    guard Self.available, beforePause[id] == nil, let modified = await Self.modificationDate(file),
          generation == started, stillWanted(), beforePause[id] == nil else { return }
    let list = await Self.open(file, id: id, in: beforePauseFolder)
    guard let list, generation == started, stillWanted(), beforePause[id] == nil else {
      // Its file went in for nothing (or was replaced by one now kept): only an unkept one is removed.
      if beforePause[id] == nil { remove(beforePauseFolder.appendingPathComponent("ContentRuleList-\(id)")) }
      return
    }
    beforePause[id] = Copy(list: list, baseURL: baseURL, modified: modified)
    try? Data(stamp.utf8).write(to: stampFile(id), options: .atomic)
  }

  private func stampFile(_ id: String) -> URL { beforePauseFolder.appendingPathComponent("ContentRuleList-\(id).stamp") }

  /// Extension `id`'s list from before its pauses as an earlier load kept it, opened again (its pauses compiled into
  /// WebKit's list still, a resume of one gives it at once): only when it was compiled from `stamp`, else it goes.
  func restoreBeforePause(_ id: String, baseURL: URL, stamp: String) async -> Bool {
    guard Self.available else { return false }
    if beforePause[id] != nil { return true }
    let started = generation
    let file = beforePauseFolder.appendingPathComponent("ContentRuleList-\(id)")
    let kept = await Task.detached(priority: .userInitiated) { [stampFile = stampFile(id)] in
      (try? String(contentsOf: stampFile, encoding: .utf8)).map { ($0, Self.fileDate(file)) }
    }.value
    var list: WKContentRuleList?
    if kept?.0 == stamp, kept?.1 != nil, let store = WKContentRuleListStore(url: beforePauseFolder) {
      list = try? await store.contentRuleList(forIdentifier: id)
    }
    guard let kept, kept.0 == stamp, let modified = kept.1, let list, generation == started, beforePause[id] == nil else {
      restoreMiss[id] = kept == nil ? "no stamp" : kept?.0 != stamp ? "another stamp" : kept?.1 == nil ? "no list file"
        : list == nil ? "the list didn't open" : "superseded"
      if beforePause[id] == nil, generation == started { dropBeforePause(id) }
      return beforePause[id] != nil
    }
    restoreMiss[id] = nil
    beforePause[id] = Copy(list: list, baseURL: baseURL, modified: modified)
    return true
  }

  /// Why extension `id`'s last `restoreBeforePause` found nothing (its trace says).
  private(set) var restoreMiss: [String: String] = [:]

  /// Extension `id`'s list from before its pauses on disk: its list file and its stamp, each there or not.
  func beforePauseOnDisk(_ id: String) -> String {
    let fm = FileManager.default
    let list = fm.fileExists(atPath: beforePauseFolder.appendingPathComponent("ContentRuleList-\(id)").path)
    return "list \(list ? "there" : "gone"), stamp \(fm.fileExists(atPath: stampFile(id).path) ? "there" : "gone")"
  }

  nonisolated private static func fileDate(_ file: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
  }

  func hasBeforePause(_ id: String) -> Bool { beforePause[id] != nil }

  /// Extension `id`'s list from before its pauses put on `controller` (under its identifier: WebKit's next add of its list
  /// replaces it): whether there was one.
  @discardableResult
  func giveBeforePause(to controller: WKUserContentController, id: String) -> Bool {
    guard Self.available, let copy = beforePause[id] else { return false }
    _ = controller.perform(Self.addSelector, with: copy.list, with: copy.baseURL)
    return true
  }

  /// No site pause of extension `id` in force any more: its list from before them goes.
  func dropBeforePause(_ id: String) {
    beforePause[id] = nil
    remove(beforePauseFolder.appendingPathComponent("ContentRuleList-\(id)"))
    remove(stampFile(id))
  }

  /// The copies of `ids` (all when nil) put on `controller`, except those in `except`: the extensions whose copy it gave.
  @discardableResult
  func give(to controller: WKUserContentController, ids: Set<String>? = nil, except: Set<String> = []) -> [String] {
    guard Self.available else { return [] }
    var given: [String] = []
    for (id, copy) in copies where (ids?.contains(id) ?? true) && !except.contains(id) {
      _ = controller.perform(Self.addSelector, with: copy.list, with: copy.baseURL)
      given.append(id)
    }
    return given.sorted()
  }

  /// When `file` last changed (nil: not there), read off the main thread.
  nonisolated static func modificationDate(_ file: URL) async -> Date? {
    await Task.detached(priority: .utility) {
      (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }.value
  }

  /// WebKit's compiled list `file` opened as extension `id`'s list: copied into `folder` under the name a store gives a
  /// list, then looked up there. Nil when the file isn't there, is cut short or comes from another WebKit version
  /// (the store's own errors), with nothing else changed.
  static func open(_ file: URL, id: String, in folder: URL) async -> WKContentRuleList? {
    let copied = await Task.detached(priority: .utility) { () -> Bool in
      let fm = FileManager.default
      do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("ContentRuleList-\(id)")
        let staged = folder.appendingPathComponent(".\(id)-\(UUID().uuidString)")
        try fm.copyItem(at: file, to: staged)
        if fm.fileExists(atPath: target.path) {
          _ = try fm.replaceItemAt(target, withItemAt: staged)
        } else {
          try fm.moveItem(at: staged, to: target)
        }
        return true
      } catch {
        return false
      }
    }.value
    guard copied, let store = WKContentRuleListStore(url: folder) else { return nil }
    return try? await store.contentRuleList(forIdentifier: id)
  }
}
