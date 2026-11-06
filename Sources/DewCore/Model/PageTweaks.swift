import Foundation

/// Page tweaks: how a site looks, from a fixed vocabulary of steps that Dew turns into its
/// own CSS and one fixed script (`PageTweakScript`). The recipe is data: the script is Dew's, the same for every tweak,
/// and reads the steps as JSON. Nothing a tweak says becomes code, and the script runs in Dew's own isolated world, where
/// the page can't see it.
///
/// Steps (each `{"verb": arguments}`):
/// - `hide`: a target (below): hidden.
/// - `style`: a target and `set`, CSS properties from `PageTweakStep.styleProperties` with values `PageTweakCheck` allows.
/// - `zoom`: the page's zoom, 0.5–3 (a number, or `{"level": n}`).
/// - `dark`: the page in dark colours (Dew inverts it, pictures and video back as they were).
/// - `font`: the page's text in one font family (a string, or `{"family": …}`): `serif`, `sans-serif`, `monospace`,
///   `system-ui`, or a font's name.
///
/// A target is a role and name, as `dew snapshot` gives them (`"role": "region", "name": "Shorts"`), with a CSS selector
/// as the fallback (`"selector"` or `"fallback"`), since class names churn: the role and name are tried first, the
/// selector when they find nothing. A role needs a name, so a step never hides every link of a page.
public enum PageTweakStep: Equatable, Sendable {
  case hide(PageTweakTarget)
  case style(PageTweakTarget, [String: String])
  case zoom(Double)
  case dark
  case font(String)

  public static let verbs: Set<String> = ["hide", "style", "zoom", "dark", "font"]
  /// What `style` may set: colour, font, size, width, spacing, display, and nothing that loads anything.
  public static let styleProperties: Set<String> = [
    "color", "background-color", "font-family", "font-size", "font-weight", "font-style", "line-height", "letter-spacing",
    "text-align", "text-decoration", "text-transform", "width", "max-width", "min-width", "height", "max-height", "min-height",
    "margin", "margin-top", "margin-bottom", "margin-left", "margin-right", "padding", "padding-top", "padding-bottom",
    "padding-left", "padding-right", "gap", "display", "opacity", "border-radius",
  ]
  public static let zoomRange: ClosedRange<Double> = 0.5...3

  /// The step from its recipe form; nil when it isn't one (`PageTweakCheck.problem` says why).
  public init?(_ value: LiveValue) {
    guard case .ok(let step) = PageTweakCheck.parse(value) else { return nil }
    self = step
  }

  /// Whether it acts on elements it has to find (and so can stop finding them).
  public var target: PageTweakTarget? {
    switch self {
    case .hide(let t), .style(let t, _): t
    default: nil
    }
  }

  /// As the page script reads it (`PageTweakScript`).
  var plan: [String: Any] {
    switch self {
    case .hide(let t): ["op": "hide", "target": t.plan]
    case .style(let t, let set): ["op": "style", "target": t.plan, "set": set]
    case .zoom(let level): ["op": "zoom", "level": level]
    case .dark: ["op": "dark"]
    case .font(let family): ["op": "font", "family": family]
    }
  }
}

/// What a `hide` or `style` step acts on.
public struct PageTweakTarget: Equatable, Sendable {
  public var role: String?
  public var name: String?
  public var selector: String?

  public init(role: String? = nil, name: String? = nil, selector: String? = nil) {
    self.role = role
    self.name = name
    self.selector = selector
  }

  public var value: [String: LiveValue] {
    var out: [String: LiveValue] = [:]
    if let role { out["role"] = .string(role) }
    if let name { out["name"] = .string(name) }
    if let selector { out["fallback"] = .string(selector) }
    return out
  }

  var plan: [String: Any] {
    var out: [String: Any] = [:]
    if let role { out["role"] = role }
    if let name { out["name"] = name }
    if let selector { out["selector"] = selector }
    return out
  }
}

/// A page tweak's steps, checked (`TweakCheck` asks this for every page tweak).
public enum PageTweakCheck {
  public enum Parsed: Equatable { case ok(PageTweakStep), problem(String) }

  public static let maxSelector = 300
  public static let maxName = 120

  /// Each step's problem, by index.
  public static func problems(_ steps: [LiveValue]) -> [(index: Int, why: String)] {
    steps.enumerated().compactMap { i, step in
      if case .problem(let why) = parse(step) { return (i, why) }
      return nil
    }
  }

  public static func parse(_ value: LiveValue) -> Parsed {
    guard let o = value.object, o.count == 1, let (verb, args) = o.first else { return .problem("isn't one step") }
    switch verb {
    case "hide":
      return target(args).map { .ok(.hide($0)) } ?? .problem("needs a role and name, or a selector, to hide")
    case "style":
      guard let t = target(args) else { return .problem("needs a role and name, or a selector, to style") }
      guard let set = args.object?["set"]?.object, !set.isEmpty, set.count <= 12 else { return .problem("sets 1 to 12 properties") }
      var props: [String: String] = [:]
      for (prop, v) in set {
        guard PageTweakStep.styleProperties.contains(prop) else { return .problem("can't set “\(prop)”") }
        guard let s = v.string ?? v.number.map({ String($0) }), isValue(s, for: prop) else { return .problem("can't set \(prop) to that") }
        props[prop] = s.trimmingCharacters(in: .whitespaces)
      }
      return .ok(.style(t, props))
    case "zoom":
      guard let level = args.number ?? args.object?["level"]?.number, PageTweakStep.zoomRange.contains(level) else {
        return .problem("zooms from 50% to 300%")
      }
      return .ok(.zoom(level))
    case "dark":
      return .ok(.dark)
    case "font":
      guard let family = (args.string ?? args.object?["family"]?.string)?.trimmingCharacters(in: .whitespaces), isFamily(family) else {
        return .problem("names one font")
      }
      return .ok(.font(family))
    default:
      return .problem("“\(verb)” isn't a page step")
    }
  }

  /// A target from a step's arguments: a role with a name, a selector, or both.
  static func target(_ args: LiveValue) -> PageTweakTarget? {
    guard let o = args.object else { return nil }
    let role = o["role"]?.string?.trimmingCharacters(in: .whitespaces).lowercased()
    let name = o["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    let selector = (o["selector"]?.string ?? o["fallback"]?.string)?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let role, role.range(of: "^[a-z]{1,30}$", options: .regularExpression) == nil { return nil }
    if let name, name.isEmpty || name.count > maxName { return nil }
    if let selector, !isSelector(selector) { return nil }
    let byRole = role != nil && name != nil
    guard byRole || selector != nil, role == nil || name != nil else { return nil }
    return PageTweakTarget(role: role, name: name, selector: selector)
  }

  /// A selector's shape: no braces, at-rules, comments, markup or statement ends, so it can't be anything but a selector
  /// (the page script also only ever hands it to `querySelectorAll`).
  static func isSelector(_ s: String) -> Bool {
    guard !s.isEmpty, s.count <= maxSelector, !s.contains("/*") else { return false }
    return s.rangeOfCharacter(from: CharacterSet(charactersIn: "{};@<\n\r\0")) == nil
  }

  /// A value a style step may set: short, plain, and nothing that loads (`url(`, `image-set(`, `@import`) or runs.
  static func isValue(_ s: String, for prop: String) -> Bool {
    let v = s.trimmingCharacters(in: .whitespaces).lowercased()
    guard !v.isEmpty, v.count <= 60, v.range(of: "^[a-z0-9#%.,() \\-\"']+$", options: .regularExpression) != nil else { return false }
    if prop == "display" { return ["none", "block", "inline", "inline-block", "flex", "inline-flex", "grid", "contents"].contains(v) }
    // Functions: colours and arithmetic only.
    if v.contains("(") {
      let allowed = ["rgb(", "rgba(", "hsl(", "hsla(", "calc(", "min(", "max(", "clamp("]
      var rest = v
      for f in allowed { rest = rest.replacingOccurrences(of: f, with: "") }
      if rest.contains("(") { return false }
    }
    return true
  }

  static func isFamily(_ s: String) -> Bool {
    s.range(of: "^[A-Za-z0-9 \\-]{1,40}$", options: .regularExpression) != nil
  }
}

/// The plan the page script reads: every active page tweak, with its site, as JSON. Every site's, so a page that goes
/// from one site to another in the same browser needs nothing new; the script picks the ones for where it is.
public enum PageTweakPlan {
  public static func plan(_ tweaks: [Tweak]) -> [[String: Any]] {
    tweaks.compactMap { t in
      guard t.recipe.knownKind == .page, let site = t.recipe.scope.site else { return nil }
      let steps = t.recipe.steps.compactMap(PageTweakStep.init).map(\.plan)
      guard !steps.isEmpty else { return nil }
      return ["id": t.id.uuidString, "site": site, "steps": steps]
    }
  }

  /// The page tweaks among `tweaks` that apply on `host`: the tweak's site or a subdomain of it.
  public static func applies(_ tweak: Tweak, toHost host: String?) -> Bool {
    guard tweak.recipe.knownKind == .page, let site = tweak.recipe.scope.site, var host = host?.lowercased() else { return false }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host == site || host.hasSuffix("." + site)
  }

  public static func json(_ plan: [[String: Any]]) -> String {
    (try? JSONSerialization.data(withJSONObject: plan, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
  }
}

/// A hide tweak from what the person pointed at ("Hide this", the pick overlay): named after what it hides, with its
/// role and name (when it has a name) and the selector the picker checked as the fallback.
public enum PageTweakFromPick {
  public static func recipe(role: String, name: String, selector: String, tag: String, site: String) -> TweakRecipe {
    let trimmed = name.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    let named = !trimmed.isEmpty && trimmed.count <= PageTweakCheck.maxName && role.range(of: "^[a-z]{1,30}$", options: .regularExpression) != nil
    let target = PageTweakTarget(role: named ? role : nil, name: named ? trimmed : nil, selector: PageTweakCheck.isSelector(selector) ? selector : nil)
    let label = named ? String(trimmed.prefix(40)) : (role.isEmpty ? tag : role)
    return TweakRecipe(name: "Hide \(label)", emoji: "🙈", kind: .page, scope: TweakWhere(site: site), steps: [.object(["hide": .object(target.value)])])
  }
}
