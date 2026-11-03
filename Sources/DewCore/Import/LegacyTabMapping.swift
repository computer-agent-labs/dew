import Foundation

/// One `ZTAB` row as read from the store, with its UUID already resolved.
struct LegacyRawTab: Sendable, Equatable {
  var pk: Int64
  var id: UUID
  var url: String?
  var title: String?
  var overriddenTitle: String?
  var faviconURL: String?
  var displayInSideView = false
  var isShared = false
  var locked = false
  var lockedURL: String?
  var collapseChildren = false
  var snoozeDate: Date?
  /// `ZTAB.ZPARENT` (a `Z_PK`, possibly of a tab in another workspace or of a skipped tab).
  var parentPK: Int64?
  /// `ZTAB.ZREPORTDATA IS NOT NULL` (false when the column does not exist in an older SigmaOS store).
  var hasReportData = false
}

/// Pure implementation of the import's tab rules for one workspace. Kept free of SQLite so the
/// rules can be unit tested directly.
enum LegacyTabMapping {
  struct Output: Equatable {
    var tabs: [LegacyTab] = []
    /// `Z_PK` → imported tab, for resolving `Workspace.primaryTab`/`secondaryTab`.
    var tabsByPK: [Int64: LegacyTab] = [:]
    var skippedFreshNewPages = 0
    var skippedUnresolvable = 0
    var unwrappedHistoryRestoreURLs = 0
    var detachedChildren = 0
    var flattenedChildren = 0
    var reorderedChildren = 0
  }

  /// Result of looking at a possibly wrapped history-restore URL.
  enum HistoryRestoreURL: Equatable {
    /// Not a `sigmaos-history:` URL; use it as is.
    case notWrapped
    /// The page the restore wrapper points at.
    case unwrapped(String)
    /// A wrapper without any usable URL.
    case unresolvable
  }

  /// Maps the `ZTAB` rows of one workspace (in `Workspace.tabs` order, i.e. `Z_FOK_WORKSPACE`)
  /// into imported tabs. Rules:
  /// 1. Fresh New Pages (`sigma://newpage…` without `reportData`) are skipped
  ///    (`BrowserTab.isFreshNewPage`); their children are orphaned to the root, as deleting a parent did in
  ///    SigmaOS (`BrowserTab.parent`).
  /// 2. `sigmaos-history://…?urls=…&current=N` becomes `urls[N]` (the page it was showing); the
  ///    per-entry form `?url=…` becomes that URL. A wrapper with no URL is skipped.
  /// 3. Each tab is put in one of the four lists (`LegacyTabList`, relative to `now`); expired snooze
  ///    dates are cleared.
  /// 4. A parent link is kept only when the parent was imported, is in the same workspace and in the
  ///    same list; otherwise the child is detached, as SigmaOS did when snoozing. Cycles are broken.
  /// 5. Depth is at most 1: a grandchild is re-attached to its root ancestor, like `makeSubtab`
  ///    re-parents the children of a new subtab.
  /// 6. Children are placed contiguously after their parent, in their original relative order;
  ///    roots keep their original relative order.
  static func map(_ rawTabs: [LegacyRawTab], now: Date) -> Output {
    var output = Output()

    // 1–3: filter and clean.
    var kept: [LegacyRawTab] = []
    var listByPK: [Int64: LegacyTabList] = [:]
    for var raw in rawTabs where listByPK[raw.pk] == nil {
      if isFreshNewPage(url: raw.url, hasReportData: raw.hasReportData) {
        output.skippedFreshNewPages += 1
        continue
      }
      if let url = raw.url {
        switch unwrapHistoryRestoreURL(url) {
        case .notWrapped: break
        case .unwrapped(let target):
          raw.url = target
          output.unwrappedHistoryRestoreURLs += 1
        case .unresolvable:
          output.skippedUnresolvable += 1
          continue
        }
      }
      if let lockedURL = raw.lockedURL {
        switch unwrapHistoryRestoreURL(lockedURL) {
        case .notWrapped: break
        case .unwrapped(let target): raw.lockedURL = target
        case .unresolvable: raw.lockedURL = nil
        }
      }
      if let snoozeDate = raw.snoozeDate, snoozeDate <= now { raw.snoozeDate = nil }
      listByPK[raw.pk] = list(isShared: raw.isShared, snoozeDate: raw.snoozeDate, displayInSideView: raw.displayInSideView, now: now)
      kept.append(raw)
    }

    // 4: valid direct parent links.
    var parentOf: [Int64: Int64] = [:]
    for raw in kept {
      guard let parentPK = raw.parentPK else { continue }
      if parentPK != raw.pk, let parentList = listByPK[parentPK], parentList == listByPK[raw.pk] {
        parentOf[raw.pk] = parentPK
      } else {
        output.detachedChildren += 1
      }
    }

    // 4: break cycles (deterministically, in tab order).
    var state: [Int64: UInt8] = [:]  // nil = unvisited, 1 = on the current path, 2 = done
    for raw in kept {
      var path: [Int64] = []
      var current = raw.pk
      while state[current] == nil {
        state[current] = 1
        path.append(current)
        guard let parent = parentOf[current] else { break }
        if state[parent] == 1 {
          parentOf[current] = nil
          output.detachedChildren += 1
          break
        }
        current = parent
      }
      for pk in path { state[pk] = 2 }
    }

    // 5: flatten to depth 1.
    var rootParentOf: [Int64: Int64] = [:]
    for raw in kept {
      guard let parent = parentOf[raw.pk] else { continue }
      var root = parent
      while let next = parentOf[root] { root = next }
      if root != parent { output.flattenedChildren += 1 }
      rootParentOf[raw.pk] = root
    }

    // 6: contiguous order.
    var childrenOf: [Int64: [Int64]] = [:]
    for raw in kept {
      if let parent = rootParentOf[raw.pk] { childrenOf[parent, default: []].append(raw.pk) }
    }
    var orderedPKs: [Int64] = []
    orderedPKs.reserveCapacity(kept.count)
    for raw in kept where rootParentOf[raw.pk] == nil {
      orderedPKs.append(raw.pk)
      orderedPKs.append(contentsOf: childrenOf[raw.pk] ?? [])
    }
    let originalOrder = kept.map(\.pk)
    var originalPredecessor: [Int64: Int64] = [:]
    for index in originalOrder.indices.dropFirst() { originalPredecessor[originalOrder[index]] = originalOrder[index - 1] }
    for index in orderedPKs.indices where rootParentOf[orderedPKs[index]] != nil {
      let newPredecessor = index > 0 ? orderedPKs[index - 1] : nil
      if originalPredecessor[orderedPKs[index]] != newPredecessor { output.reorderedChildren += 1 }
    }

    let rawByPK = Dictionary(kept.map { ($0.pk, $0) }, uniquingKeysWith: { first, _ in first })
    for pk in orderedPKs {
      guard let raw = rawByPK[pk], let list = listByPK[pk] else { continue }
      let tab = LegacyTab(
        id: raw.id,
        url: raw.url,
        title: raw.title,
        overriddenTitle: raw.overriddenTitle,
        faviconURL: raw.faviconURL,
        displayInSideView: raw.displayInSideView,
        isShared: raw.isShared,
        locked: raw.locked,
        lockedURL: raw.lockedURL,
        collapseChildren: raw.collapseChildren,
        snoozeDate: raw.snoozeDate,
        parentID: rootParentOf[pk].flatMap { rawByPK[$0]?.id },
        list: list
      )
      output.tabs.append(tab)
      output.tabsByPK[pk] = tab
    }
    return output
  }

  /// `BrowserTab.isFreshNewPage`: a New Page that never received an AI report.
  static func isFreshNewPage(url: String?, hasReportData: Bool) -> Bool {
    guard let url else { return false }
    return BrowserTab.isNewPageAddress(url) && !hasReportData
  }

  /// Unwraps a history-restore URL (`sigmaos-history://`, `history-restore.html`).
  static func unwrapHistoryRestoreURL(_ string: String) -> HistoryRestoreURL {
    guard string.lowercased().hasPrefix("sigmaos-history:") else { return .notWrapped }
    guard let items = URLComponents(string: string)?.queryItems else { return .unresolvable }
    let urls = items.filter { $0.name == "urls" }.map(\.value)
    if let index = items.first(where: { $0.name == "current" })?.value.flatMap({ Int($0) }),
       urls.indices.contains(index), let url = urls[index], !url.isEmpty {
      return .unwrapped(url)
    }
    if let url = items.first(where: { $0.name == "url" })?.value, !url.isEmpty {
      return .unwrapped(url)
    }
    if let url = urls.last(where: { !($0 ?? "").isEmpty }) ?? nil {
      return .unwrapped(url)
    }
    return .unresolvable
  }

  /// List membership with the precedence shared > snoozed > side > primary.
  static func list(isShared: Bool, snoozeDate: Date?, displayInSideView: Bool, now: Date) -> LegacyTabList {
    if isShared { return .shared }
    if let snoozeDate, snoozeDate > now { return .snoozed }
    if displayInSideView { return .side }
    return .primary
  }
}
