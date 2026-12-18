import Foundation

/// Site pauses Dew applies itself on WebKit pages, rather than WebKit's compile of an extension's whole list for each one
/// (seconds of CPU for a blocker's pause or resume): which rules are one, and which of them a switch of the whole list
/// on the site's pages matches Chrome for.
public enum WebKitSitePauses {
  /// A rule of the strict shape of a site pause: `allowAllRequests` for every tab, for its sites' pages (`main_frame`,
  /// and maybe their frames elsewhere, `sub_frame`), by `requestDomains` or a `||site^` filter and nothing else. `frames`:
  /// it covers the sites' frames in other sites' pages too, which a switch on pages can't, so WebKit compiles it as well.
  public struct Pause: Equatable, Sendable {
    public let sites: [String]
    public let frames: Bool
    public let priority: Int
  }

  /// `rule` as a strict site pause, or nil for anything else (it goes to WebKit's compile, which is exact).
  public static func sitePause(_ rule: [String: Any]) -> Pause? {
    guard (rule["action"] as? [String: Any])?["type"] as? String == "allowAllRequests",
          let condition = rule["condition"] as? [String: Any],
          Set(condition.keys).isSubset(of: ["requestDomains", "urlFilter", "resourceTypes", "isUrlFilterCaseSensitive"]),
          let types = condition["resourceTypes"] as? [String], types.contains("main_frame"),
          Set(types).isSubset(of: ["main_frame", "sub_frame"]) else { return nil }
    var sites: [String]
    switch (condition["requestDomains"], condition["urlFilter"]) {
    case (let domains as [String], nil):
      sites = domains.map { $0.lowercased() }
    case (nil, let filter as String):
      guard filter.hasPrefix("||"), filter.hasSuffix("^") else { return nil }
      sites = [String(filter.dropFirst(2).dropLast()).lowercased()]
    default:
      return nil
    }
    guard !sites.isEmpty, sites.allSatisfy(isSite) else { return nil }
    sites = Array(Set(sites)).sorted()
    return Pause(sites: sites, frames: types.contains("sub_frame"), priority: (rule["priority"] as? NSNumber)?.intValue ?? 1)
  }

  /// A host name as a site (`localhost`, or dotted labels of letters, digits and hyphens): no wildcard, port, path or
  /// filter syntax.
  static func isSite(_ site: String) -> Bool {
    let labels = site.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count > 1 || site == "localhost" else { return false }
    return labels.allSatisfy { label in
      !label.isEmpty && label.first != "-" && label.last != "-"
        && label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
    }
  }

  /// The highest priority among `rules` that aren't an allow (0 when none): a pause at or above it lets every request of
  /// its sites' pages through in Chrome (an allow wins a tie), so a switch for the whole list matches it.
  public static func topBlockPriority(_ rules: [[String: Any]]) -> Int {
    rules.reduce(0) { top, rule in
      let type = (rule["action"] as? [String: Any])?["type"] as? String
      guard type != "allow", type != "allowAllRequests" else { return top }
      return max(top, (rule["priority"] as? NSNumber)?.intValue ?? 1)
    }
  }

  /// The pauses Dew holds out of `dynamic` and `session`: each strict page-only pause (not `frames`) at or above every
  /// other rule's priority (theirs and `staticTop`, the static rulesets'). The rules that go to WebKit, the sites held, and
  /// the held pauses WebKit has compiled in after them (by `key`, per kind).
  ///
  /// A held pause costs no compile, but WebKit puts the extension's whole list back on every page as any compile of it
  /// lands, its held pauses not in it, until Dew takes it off again. So a kind whose rules change anyway (`changes`: the
  /// rules about to go differ from what WebKit has, so it compiles them) takes every held pause of its kind with it, and
  /// those pauses are in WebKit's list from then on (`compiledIn`). While only held pauses change, the ones compiled in
  /// stay in what goes (no change, no compile) and the rest are held. One compiled in that the extension took back (a
  /// resume) changes what goes: one compile, every held pause of the kind in it again.
  ///
  /// Not before WebKit has applied a state of the extension since it loaded (`foldsIn` false): a pause compiled in then has
  /// no list from before it for its resume (Dew keeps that list from WebKit's applied one), so the kind compiles without its
  /// held pauses and they stay held, to go in with a later compile.
  public static func hold(dynamic: [[String: Any]], session: [[String: Any]], staticTop: Int, foldsIn: Bool = true,
                          compiledIn: [String: Set<String>] = [:], changes: (String, [[String: Any]]) -> Bool = { _, _ in false })
    -> (dynamic: [[String: Any]], session: [[String: Any]], sites: [String], compiledIn: [String: Set<String>]) {
    let top = max(staticTop, topBlockPriority(dynamic + session))
    var sites: Set<String> = []
    var compiled: [String: Set<String>] = [:]
    func plan(_ kind: String, _ rules: [[String: Any]]) -> [[String: Any]] {
      let pauses = rules.map { rule -> String? in
        guard let pause = sitePause(rule), !pause.frames, pause.priority >= top else { return nil }
        sites.formUnion(pause.sites)
        return key(rule)
      }
      let had = compiledIn[kind] ?? []
      // Without folding: every rule but the held pauses WebKit doesn't have compiled in.
      let plain = zip(rules, pauses).filter { $1.map(had.contains) ?? true }.map(\.0)
      if foldsIn, changes(kind, plain) {
        compiled[kind] = Set(pauses.compactMap { $0 })
        return rules
      }
      compiled[kind] = Set(pauses.compactMap { $0 }).intersection(had)
      return plain
    }
    let keptDynamic = plan("dynamic", dynamic), keptSession = plan("session", session)
    return (keptDynamic, keptSession, sites.sorted(), compiled.filter { !$0.value.isEmpty })
  }

  /// A rule as Dew knows it compiled in: its JSON, keys sorted.
  public static func key(_ rule: [String: Any]) -> String {
    (try? JSONSerialization.data(withJSONObject: rule, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  /// The highest priority of a rule that isn't an allow in the static ruleset `file`: 0 for one that doesn't read.
  public static func staticTopPriority(_ file: URL) -> Int {
    guard let data = try? Data(contentsOf: file), let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return 0 }
    return topBlockPriority(rules)
  }

  /// `rules` with each `allowAllRequests` rule for both `main_frame` and `sub_frame` as two: the rule for `main_frame`
  /// alone (its id), and a twin for `sub_frame` alone (a free id from the top of the range down). WebKit's translation
  /// scopes an `allowAllRequests` rule that names `main_frame` to the page's top address and drops `sub_frame`, so the
  /// rule's frames in other sites' pages stay blocked; a rule for `sub_frame` alone is scoped to the frame's address, as
  /// in Chrome. Same input, same ids (a state's hash stays put).
  public static func splitFrameAllows(_ rules: [[String: Any]]) -> [[String: Any]] {
    var used = Set(rules.compactMap { ($0["id"] as? NSNumber)?.intValue })
    var next = Int(Int32.max)
    var out: [[String: Any]] = []
    for rule in rules {
      guard (rule["action"] as? [String: Any])?["type"] as? String == "allowAllRequests",
            var condition = rule["condition"] as? [String: Any],
            let types = condition["resourceTypes"] as? [String], types.contains("main_frame"), types.contains("sub_frame") else {
        out.append(rule)
        continue
      }
      var pages = rule
      condition["resourceTypes"] = ["main_frame"]
      pages["condition"] = condition
      out.append(pages)
      while used.contains(next) { next -= 1 }
      used.insert(next)
      var frames = rule
      condition["resourceTypes"] = ["sub_frame"]
      frames["condition"] = condition
      frames["id"] = next
      out.append(frames)
    }
    return out
  }
}
