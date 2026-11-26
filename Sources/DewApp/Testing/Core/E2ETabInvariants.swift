import DewCore
import Foundation

/// The sidebar tab-tree invariants, checked on model snapshots after every
/// simulated drag / close / undo in the UI suites and throughout the 500-tab stress.
///
///  1 order        sidebar sections render the model order (rendered rows keep the relative model order)
///  2 depth        a parent can't itself have a parent
///  3 contiguity   a parent's children come immediately after it
///  4 same-area    parent and children share side/shared
///  6 first-not-subpage  the first tab of each section is top level
///  7 primary/secondary  active pointers point at a valid tab of the right area (or nil)
///  8 pending-deletion   done tabs are not in the ordered list
///  9 locked-order  the Locked section comes first: no unlocked Main page (not a subpage) before a locked one
/// 10 special-last  special workspaces come after regular ones, Quick before Shared with me (`Workspace.specialRank`)
/// 11 persistence   the tree read back from disk equals the live tree (`persisted(…)`)
/// 12 quick-settled nothing in Quick is locked
/// plus: unique (a tab appears once across all workspaces) and parent-exists.
enum E2ETabInvariants {
  struct Violation: Sendable, CustomStringConvertible {
    var workspace: String
    var rule: String
    var detail: String
    var description: String { "[\(workspace)] \(rule): \(detail)" }
  }

  /// Workspace name in violations: its title, or its position in private runs (`E2EPrivacy`).
  private static func label(_ ws: E2EWorkspaceSnapshot) -> String {
    if E2EPrivacy.enabled { return "workspace #\(ws.index + 1)" }
    return ws.title.isEmpty ? String(ws.id.prefix(8)) : ws.title
  }

  static func check(_ workspaces: [E2EWorkspaceSnapshot], context: E2ETreeContext = E2ETreeContext()) -> [Violation] {
    var out: [Violation] = []
    var owner: [String: String] = [:]
    var seenSpecial = false
    var seenShared = false
    var seenAgents = false
    for ws in workspaces.sorted(by: { $0.index < $1.index }) {
      func v(_ rule: String, _ detail: String) { out.append(Violation(workspace: label(ws), rule: rule, detail: detail)) }
      let tabs = ws.tabs
      var index: [String: Int] = [:]
      for (i, t) in tabs.enumerated() {
        if let other = owner[t.id] { v("unique", "tab \(t.id.prefix(8)) also in workspace \(other.prefix(8))") }
        owner[t.id] = ws.id
        if index[t.id] != nil { v("unique", "tab \(t.id.prefix(8)) appears twice") }
        index[t.id] = i
      }
      // 10. Special workspaces after regular ones.
      if ws.isSpecial { seenSpecial = true } else if seenSpecial { v("10-special-last", "regular workspace after a special one") }
      let isQuick = ws.id == Workspace.quickWorkspaceId.uuidString
      let isAgents = ws.id == Workspace.agentsWorkspaceId.uuidString
      if isQuick, seenShared || seenAgents { v("10-special-last", "Quick after Agents or Shared with me") }
      if isAgents, seenShared { v("10-special-last", "Agents after Shared with me") }
      if isAgents { seenAgents = true }
      if ws.id == Workspace.sharedWithMeWorkspaceId.uuidString { seenShared = true }
      if isQuick {
        // 12. Nothing locked in Quick.
        for t in tabs where t.isLocked {
          v("12-quick-settled", "tab \(t.id.prefix(8)) locked in Quick")
        }
      }
      // 8. Pending deletion.
      if ws.pendingDeletionInList > 0 { v("8-pending-deletion", "\(ws.pendingDeletionInList) done tab(s) still in the list") }
      for (i, t) in tabs.enumerated() {
        guard let pid = t.parentID else { continue }
        guard let pi = index[pid] else { v("parent-exists", "tab \(t.id.prefix(8)) parent \(pid.prefix(8)) not in workspace"); continue }
        let parent = tabs[pi]
        if parent.parentID != nil { v("2-depth", "tab \(t.id.prefix(8)) → parent \(pid.prefix(8)) → \(parent.parentID!.prefix(8))") }
        if pi >= i { v("3-contiguity", "child \(t.id.prefix(8)) at \(i) precedes parent at \(pi)") }
        else if tabs[(pi + 1)..<i].contains(where: { $0.parentID != pid }) {
          v("3-contiguity", "child \(t.id.prefix(8)) at \(i) separated from parent at \(pi)")
        }
        if parent.area != t.area { v("4-same-area", "child \(t.id.prefix(8)) \(t.area) vs parent \(parent.area)") }
      }
      // 6. First tab of each visible section is top level.
      for area in [E2ETabSnapshot.Area.main, .side] {
        if let first = tabs.first(where: { $0.area == area }), first.parentID != nil {
          v("6-first-not-subpage", "first \(area) tab \(first.id.prefix(8)) is a sub-page")
        }
      }
      // 7. Active pointers.
      if let p = ws.primaryTabID {
        if let i = index[p] {
          if tabs[i].area == .side { v("7-primary", "primary is \(tabs[i].area)") }
        } else { v("7-primary", "primary \(p.prefix(8)) not in workspace") }
      }
      if let s = ws.secondaryTabID {
        if let i = index[s] {
          if tabs[i].area != .side { v("7-secondary", "secondary is \(tabs[i].area)") }
        } else { v("7-secondary", "secondary \(s.prefix(8)) not in workspace") }
      }
      // 9. With Classic sidebar on and "Keep locked pages on top", as before the Locked section: locked tabs first within
      // each sibling group.
      if context.orderedLockedTabList {
        var groups: [String: [E2ETabSnapshot]] = [:]
        for t in tabs { groups["\(t.area.rawValue)/\(t.parentID ?? "-")", default: []].append(t) }
        for (g, members) in groups {
          if let firstUnlocked = members.firstIndex(where: { !$0.isLocked }), members[firstUnlocked...].contains(where: \.isLocked) {
            v("9-locked-order", "unlocked tab before a locked one in group \(g.prefix(20))")
          }
        }
      }
      // 9. The Locked section first (`LockedSection`): Main's pages that aren't subpages, locked ones before the others.
      if context.checksLockedSection {
        let roots = tabs.filter { $0.area == .main && $0.parentID == nil }
        if let firstUnlocked = roots.firstIndex(where: { !$0.isLocked }), roots[firstUnlocked...].contains(where: \.isLocked) {
          v("9-locked-order", "unlocked page \(roots[firstUnlocked].id.prefix(8)) before a locked one in Main")
        }
      }
      // 1. Display order = model order (relative order of the rendered rows, per section).
      if let rendered = context.renderedTabRows, context.renderedWorkspaceID == ws.id {
        let renderedSet = Set(rendered)
        let modelOrder = tabs.map(\.id).filter { renderedSet.contains($0) }
        var renderedUnique: [String] = []
        var seen = Set<String>()
        for id in rendered where seen.insert(id).inserted { renderedUnique.append(id) }
        for area in [E2ETabSnapshot.Area.main, .side] {
          let ids = Set(tabs.filter { $0.area == area }.map(\.id))
          let r = renderedUnique.filter { ids.contains($0) }
          let m = modelOrder.filter { ids.contains($0) }
          if r != m { v("1-order", "\(area) rows \(r.map { String($0.prefix(4)) }) ≠ model \(m.map { String($0.prefix(4)) })") }
        }
      }
    }
    return out
  }

  /// 11. Persistence discipline: the tree read back from disk must equal the live one (ids, order, hierarchy, areas,
  /// active pointers). Titles/loading are volatile and ignored.
  static func persisted(live: [E2EWorkspaceSnapshot], disk: [E2EWorkspaceSnapshot]) -> [Violation] {
    var out: [Violation] = []
    let diskByID = Dictionary(disk.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for ws in live {
      func v(_ detail: String) { out.append(Violation(workspace: label(ws), rule: "11-persistence", detail: detail)) }
      guard let d = diskByID[ws.id] else { v("workspace missing on disk"); continue }
      let sameIDs = d.tabs.map(\.id) == ws.tabs.map(\.id)
      if !sameIDs { v("tab order differs (live \(ws.tabs.count), disk \(d.tabs.count))") }
      if sameIDs && d.tabs.map(\.parentID) != ws.tabs.map(\.parentID) { v("hierarchy differs") }
      if sameIDs && d.tabs.map(\.area) != ws.tabs.map(\.area) { v("areas differ") }
      if d.primaryTabID != ws.primaryTabID { v("primary tab differs (live \(ws.primaryTabID?.prefix(8) ?? "nil"), disk \(d.primaryTabID?.prefix(8) ?? "nil"))") }
      if d.secondaryTabID != ws.secondaryTabID { v("secondary tab differs") }
    }
    if Set(disk.map(\.id)) != Set(live.map(\.id)) {
      out.append(Violation(workspace: "*", rule: "11-persistence", detail: "workspace set differs: live \(live.count) disk \(disk.count)"))
    }
    return out
  }

  /// Conservation across an operation: no tab lost or duplicated (ids compared as multisets).
  static func conservation(before: [E2EWorkspaceSnapshot], after: [E2EWorkspaceSnapshot], expectRemoved: Set<String> = [],
                           expectAdded: Set<String> = []) -> [String] {
    var problems: [String] = []
    let a = before.flatMap { $0.tabs.map(\.id) }
    let b = after.flatMap { $0.tabs.map(\.id) }
    let setA = Set(a), setB = Set(b)
    if b.count != setB.count { problems.append("duplicated ids after: \(b.count - setB.count)") }
    let lost = setA.subtracting(setB).subtracting(expectRemoved)
    let gained = setB.subtracting(setA).subtracting(expectAdded)
    if !lost.isEmpty { problems.append("lost \(lost.count): \(lost.prefix(5).map { String($0.prefix(8)) }.joined(separator: ","))") }
    if !gained.isEmpty { problems.append("unexpected new \(gained.count): \(gained.prefix(5).map { String($0.prefix(8)) }.joined(separator: ","))") }
    return problems
  }
}
