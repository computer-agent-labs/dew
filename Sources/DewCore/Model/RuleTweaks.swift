import Foundation

public enum TweakRuleTarget: String, Codable, Equatable, Hashable, Sendable {
  case site
  case page
}

/// Something a page has: a part of it (as `hide` names one: a role and name, a selector), or a part that shows some words.
/// More than one `text`: any of them. Words alone are read, so Dew can say what's missing, but no rule runs on them: a page
/// can say a word anywhere (`isPlaced`).
public struct PageCondition: Hashable, Sendable {
  public static let maxTexts = 5
  public static let maxText = 120

  public var part: PageTweakTarget?
  public var text: [String]

  public init(part: PageTweakTarget? = nil, text: [String] = []) {
    self.part = part
    self.text = text
  }

  /// `"Delivered"`, or `{role, name, selector, text}` with at least one way to find it. A key it doesn't know is refused:
  /// a newer Dew's narrower condition never runs here as a wider one.
  public init?(_ value: LiveValue) {
    if let words = value.string {
      guard let text = Self.words(words) else { return nil }
      self.init(text: [text])
      return
    }
    guard let fields = value.object, Set(fields.keys).isSubset(of: ["role", "name", "selector", "fallback", "text"]) else { return nil }
    var text: [String] = []
    if let said = fields["text"] {
      let all = said.array ?? [said]
      text = all.compactMap { $0.string.flatMap(Self.words) }
      guard !text.isEmpty, text.count == all.count, text.count <= Self.maxTexts else { return nil }
    }
    var part: PageTweakTarget?
    if fields.keys.contains(where: { $0 != "text" }) {
      guard let target = PageTweakCheck.target(value) else { return nil }
      part = target
    }
    guard part != nil || !text.isEmpty else { return nil }
    self.init(part: part, text: text)
  }

  public var value: LiveValue {
    var fields = part?.value ?? [:]
    if !text.isEmpty { fields["text"] = text.count == 1 ? .string(text[0]) : .array(text.map(LiveValue.string)) }
    return .object(fields)
  }

  /// It names one spot of the page, not the whole of it.
  public var isPlaced: Bool {
    guard let part, !["main", "document", "application"].contains(part.role) else { return false }
    guard let selector = part.selector else { return true }
    return selector.split(separator: ",").allSatisfy { one in
      let last = one.split(whereSeparator: { " >+~".contains($0) }).last ?? ""
      let tag = last.prefix { $0.isLetter || $0.isNumber || $0 == "-" }.lowercased()
      return one.contains(where: { "#.[".contains($0) }) && !["html", "body", "main"].contains(tag)
    }
  }

  private static func words(_ text: String) -> String? {
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return !words.isEmpty && words.count <= maxText && TweakCheck.isPlainName(words) ? words : nil
  }
}

/// When a rule does its thing: a page has something (`has`), or had one thing and then has another (`had`, then `has`).
/// `pages` keeps it to addresses of one shape, and `only` to one page.
public struct RuleTrigger: Hashable, Sendable {
  public var had: PageCondition?
  public var has: PageCondition
  /// The start of the address's path: `/*/*/pull/#`. `*` is any one part, `#` a number. What it covers names the thing
  /// a page is about, so a pull request's Files page is the same thing as its conversation.
  public var pages: String?
  public var only: URL?

  public init(had: PageCondition? = nil, has: PageCondition, pages: String? = nil, only: URL? = nil) {
    self.had = had
    self.has = has
    self.pages = pages
    self.only = only
  }

  init?(_ value: LiveValue) {
    guard let fields = value.object, Set(fields.keys).isSubset(of: ["had", "has", "pages", "url"]),
          let has = fields["has"].flatMap(PageCondition.init) else { return nil }
    var had: PageCondition?
    if let before = fields["had"] {
      guard let condition = PageCondition(before), condition != has else { return nil }
      had = condition
    }
    var pages: String?
    if let shape = fields["pages"] {
      guard let text = shape.string, Self.isShape(text) else { return nil }
      pages = text
    }
    self.init(had: had, has: has, pages: pages)
    if let page = fields["url"] {
      guard let url = page.string.flatMap(CommandTweakCheck.webURL), thing(url) != nil else { return nil }
      only = url
    }
  }

  var value: LiveValue {
    var fields = ["has": has.value]
    if let had { fields["had"] = had.value }
    if let pages { fields["pages"] = .string(pages) }
    if let only { fields["url"] = .string(only.absoluteString) }
    return .object(fields)
  }

  /// What the page at `url` is about, the same for every address of it: its host and the part of the path `pages` covers,
  /// or without one its whole address. Nil: not a page this is for.
  public func thing(_ url: URL?) -> String? {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          var host = url.host()?.lowercased() else { return nil }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    let path = url.path().split(separator: "/")
    var thing = host
    if let pages {
      let shape = pages.split(separator: "/")
      guard path.count >= shape.count else { return nil }
      for (want, part) in zip(shape, path) {
        let fits = want == "*" || (want == "#" ? part.allSatisfy { ("0"..."9").contains($0) } : want == part)
        guard fits else { return nil }
      }
      thing += "/" + path.prefix(shape.count).joined(separator: "/")
    } else {
      thing += "/" + path.joined(separator: "/")
      if let query = url.query() { thing += "?" + query }
      // An app that keeps its place after the #.
      if let place = url.fragment(), place.hasPrefix("/") || place.hasPrefix("!") { thing += "#" + place }
    }
    if let only {
      var anywhere = self
      anywhere.only = nil
      guard anywhere.thing(only) == thing else { return nil }
    }
    return thing
  }

  static func isShape(_ text: String) -> Bool {
    text.count <= 200 && text.range(of: "^(/([*#]|[A-Za-z0-9._~%@+-]+)){1,12}/?$", options: .regularExpression) != nil
  }
}

/// Where a rule puts a page: a workspace, a folder by its name (made when there's none), or a folder in a workspace. Without
/// a workspace it stays in its own.
public struct RulePlace: Hashable, Sendable {
  public static let maxFolder = 60

  public var workspaceID: UUID?
  public var folder: String?

  public init(workspaceID: UUID? = nil, folder: String? = nil) {
    self.workspaceID = workspaceID
    self.folder = folder
  }

  /// A folder's name as it's compared: "done " is "Done".
  static func same(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
  }
}

/// A rule's steps: `when` first, then what Dew does.
public enum RuleTweakStep: Equatable, Sendable {
  case when(RuleTrigger)
  case closeAfterLeaving(seconds: Int)
  case moveAfterLeaving(seconds: Int, to: RulePlace)
  /// A needs-you card for the page, or a notification while Dew isn't in front.
  case needsYou

  public static let verbs: Set<String> = ["when", "close-after-leaving", "move-after-leaving", "needs-you"]

  /// How long after the person left the page; nil: it doesn't wait for that.
  var seconds: Int? {
    switch self {
    case .closeAfterLeaving(let seconds), .moveAfterLeaving(let seconds, _): seconds
    case .when, .needsYou: nil
    }
  }

  public init?(_ value: LiveValue) {
    guard case .ok(let step) = RuleTweakCheck.parse(value) else { return nil }
    self = step
  }

  public var value: LiveValue {
    switch self {
    case .when(let trigger): .object(["when": trigger.value])
    case .closeAfterLeaving(let seconds): .object(["close-after-leaving": .object(["seconds": .number(Double(seconds))])])
    case .moveAfterLeaving(let seconds, let place): .object(["move-after-leaving": .object(Self.fields(seconds, place))])
    case .needsYou: .object(["needs-you": .object([:])])
    }
  }

  private static func fields(_ seconds: Int, _ place: RulePlace) -> [String: LiveValue] {
    var fields: [String: LiveValue] = ["seconds": .number(Double(seconds))]
    if let id = place.workspaceID { fields["workspace"] = .string(id.uuidString) }
    if let folder = place.folder { fields["folder"] = .string(folder) }
    return fields
  }
}

public enum RuleTweakCheck {
  public enum Parsed: Equatable {
    case ok(RuleTweakStep)
    case problem(String)
  }

  /// Steps as a draft may write them, each part where it goes: what narrows a “when” (`pages`, `url`) inside it when it was
  /// put beside it, and what Dew then does a step of its own. Anything else stays as it is, for `parse` to refuse.
  public static func apart(_ steps: [LiveValue]) -> [LiveValue] {
    steps.flatMap { step -> [LiveValue] in
      guard var object = step.object, object.count > 1, var when = object.removeValue(forKey: "when")?.object else { return [step] }
      for key in ["pages", "url"] where when[key] == nil {
        if let narrows = object.removeValue(forKey: key) { when[key] = narrows }
      }
      return [.object(["when": .object(when)])] + object.sorted { $0.key < $1.key }.map { .object([$0.key: $0.value]) }
    }
  }

  public static func problems(_ steps: [LiveValue]) -> [(index: Int, why: String)] {
    var out: [(Int, String)] = [], order: [(Int, String)] = []
    for (index, step) in steps.enumerated() {
      switch parse(step) {
      case .problem(let why): out.append((index, why))
      case .ok(.when) where index > 0: order.append((index, "is a second “when”: a rule starts with its one"))
      case .ok(.when): break
      case .ok where index == 0: order.append((index, "comes after a “when”"))
      case .ok where index > 1: order.append((index, "is one thing too many: a rule does one"))
      case .ok: break
      }
    }
    if out.isEmpty, order.isEmpty, steps.count == 1 { order.append((0, "needs a step after it: what Dew does")) }
    return out.isEmpty ? order : out
  }

  public static func parse(_ value: LiveValue) -> Parsed {
    guard let object = value.object, object.count == 1, let (verb, fields) = object.first else {
      return .problem("isn't one rule step")
    }
    switch verb {
    case "when":
      guard let trigger = RuleTrigger(fields) else {
        return .problem("needs the part of the page that “has” it: a role and name or a selector, with its words as “text” (and “had”, “pages” or “url” if it narrows)")
      }
      guard trigger.has.isPlaced, trigger.had?.isPlaced != false else {
        return .problem("needs the one part of the page that says it, by a role and name or a selector: words alone, or the whole page, can match anything")
      }
      return .ok(.when(trigger))
    case "close-after-leaving":
      guard let only = fields.object, Set(only.keys) == ["seconds"], let seconds = seconds(only) else { return .problem("needs seconds from 1 to 60") }
      return .ok(.closeAfterLeaving(seconds: seconds))
    case "move-after-leaving":
      guard let place = fields.object, Set(place.keys).isSubset(of: ["seconds", "workspace", "folder"]), let seconds = seconds(place) else {
        return .problem("needs seconds from 1 to 60, and a “workspace”, a “folder” or both")
      }
      var to = RulePlace()
      if let workspace = place["workspace"] {
        guard let id = workspace.string.flatMap(UUID.init(uuidString:)) else { return .problem("needs its workspace's id") }
        to.workspaceID = id
      }
      if let folder = place["folder"] {
        guard let name = folder.string?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.count <= RulePlace.maxFolder,
              TweakCheck.isPlainName(name) else { return .problem("needs a folder's name, one line of up to \(RulePlace.maxFolder) characters") }
        to.folder = name
      }
      guard to != RulePlace() else { return .problem("needs a “workspace”, a “folder” or both") }
      return .ok(.moveAfterLeaving(seconds: seconds, to: to))
    case "needs-you":
      guard fields.object?.isEmpty == true else { return .problem("takes nothing: {\"needs-you\": {}}") }
      return .ok(.needsYou)
    default:
      return .problem("“\(verb)” isn't a rule step")
    }
  }

  private static func seconds(_ fields: [String: LiveValue]) -> Int? {
    guard let raw = fields["seconds"]?.number, raw.isFinite, let seconds = Int(exactly: raw), (1...60).contains(seconds) else { return nil }
    return seconds
  }
}

public extension TweakRecipe {
  /// The words a drafted rule waits for without saying where on the page: Dew looks for their places (`PagePlaces`).
  var wordsWithoutAPlace: [String] {
    guard knownKind == .rule, let trigger = steps.first?.object?["when"].flatMap(RuleTrigger.init) else { return [] }
    return [trigger.had, trigger.has].compactMap { $0 }.filter { !$0.isPlaced }.flatMap(\.text)
  }

  /// A rule's trigger; nil for anything else.
  var trigger: RuleTrigger? {
    guard knownKind == .rule, case .when(let trigger) = steps.first.flatMap(RuleTweakStep.init) else { return nil }
    return trigger
  }

  /// What a rule does when its trigger happens; nil for anything else.
  var ruleAction: RuleTweakStep? {
    guard knownKind == .rule, steps.count == 2 else { return nil }
    return RuleTweakStep(steps[1])
  }
}

public struct TweakInferredScope: Equatable, Hashable, Sendable {
  public var target: TweakRuleTarget
  public var whereToApply: TweakWhere
  public var pageURL: URL?

  public init(target: TweakRuleTarget, whereToApply: TweakWhere, pageURL: URL? = nil) {
    self.target = target
    self.whereToApply = whereToApply
    self.pageURL = pageURL
  }
}

/// Infers the default breadth of a repeated request. It never crosses sites. "Here" is the workspace for a rule about its
/// pages; for something on a page ("the next button here") it's the site, so `hereIsTheWorkspace` is false.
public enum TweakScopeInference {
  public static func infer(
    request: String,
    site: String,
    currentWorkspaceID: UUID? = nil,
    currentWorkspaceTitle: String? = nil,
    currentPageURL: URL? = nil,
    hereIsTheWorkspace: Bool = true
  ) -> TweakInferredScope? {
    guard let normalizedSite = TweakCheck.site(site) else { return nil }
    let words = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let pageOnly = [
      "only this page", "this page only", "just this page",
      "this pull request only", "this pr only", "this merge request only",
    ].contains { words.contains($0) }
    if pageOnly {
      guard let currentPageURL, TweakCheck.site(currentPageURL.absoluteString) == normalizedSite else { return nil }
      return TweakInferredScope(target: .page, whereToApply: TweakWhere(site: normalizedSite), pageURL: currentPageURL)
    }

    let wordSet = Set(words.split { !$0.isLetter && !$0.isNumber }.map(String.init))
    let workspaceMentioned = (hereIsTheWorkspace && wordSet.contains("here"))
      || words.contains("this workspace")
      || currentWorkspaceTitle.map { words.contains("in \($0.lowercased())") } == true
      || currentWorkspaceTitle.map { words.contains("\($0.lowercased()) workspace") } == true
    let workspace = workspaceMentioned ? currentWorkspaceID : nil
    return TweakInferredScope(target: .site, whereToApply: TweakWhere(site: normalizedSite, workspaceID: workspace))
  }
}

/// What Dew knows about GitHub's pull requests: how they're found, for the preset rule. The rule itself is like any other.
public enum GitHubPullRequests {
  public static let pages = "/*/*/pull/#"
  /// The label in the pull request's own header, new page and old. The ones of other pull requests its timeline mentions
  /// are small, or without `reviewable_state`.
  public static let label = PageTweakTarget(selector: #"[data-component="StateLabel"][data-status]:not([data-size="small"]), .State[reviewable_state]"#)

  /// Open, then merged.
  public static func merged(only: URL? = nil) -> RuleTrigger {
    RuleTrigger(had: PageCondition(part: label, text: ["Open", "Draft"]), has: PageCondition(part: label, text: ["Merged"]),
                pages: pages, only: only)
  }

  /// What the label can say.
  private static let states = ["Open", "Draft", "Merged", "Closed"]

  /// A rule for pull requests' pages that waits for what the label says reads the label itself, however it was drafted: as
  /// words alone, or by a selector of its own for it. One that tells the person waits for the change to it.
  public static func readingTheLabel(_ recipe: TweakRecipe) -> TweakRecipe {
    guard recipe.knownKind == .rule, recipe.scope.site == "github.com",
          var trigger = recipe.steps.first?.object?["when"].flatMap(RuleTrigger.init) else { return recipe }
    let path = (trigger.pages ?? trigger.only?.path() ?? "").split(separator: "/")
    guard path.count >= 4, path[2] == "pull" else { return recipe }
    func isLabel(_ condition: PageCondition) -> Bool {
      let words = condition.text.map { $0.lowercased() }
      guard !words.isEmpty, words.allSatisfy({ word in states.contains { $0.lowercased() == word } }) else { return false }
      guard let part = condition.part else { return true }
      return part.role == nil && ["StateLabel", ".State", "reviewable_state"].contains { part.selector?.contains($0) == true }
    }
    func onLabel(_ condition: PageCondition) -> PageCondition {
      isLabel(condition) ? PageCondition(part: label, text: condition.text) : condition
    }
    trigger.had = trigger.had.map(onLabel)
    if trigger.had == nil, isLabel(trigger.has), recipe.steps.last?.object?["needs-you"] != nil {
      let after = trigger.has.text.map { $0.lowercased() }, before = states.filter { !after.contains($0.lowercased()) }
      if !before.isEmpty { trigger.had = PageCondition(part: label, text: before) }
    }
    trigger.has = onLabel(trigger.has)
    var recipe = recipe
    recipe.steps[0] = .object(["when": trigger.value])
    return recipe
  }
}

public extension RuleTweakCheck {
  /// A rule's steps for the one page at `page`, whatever its trigger still lacks; nil when they have no trigger to read.
  static func steps(_ steps: [LiveValue], onlyFor page: URL?) -> [LiveValue]? {
    guard let page, var trigger = steps.first?.object?["when"].flatMap(RuleTrigger.init) else { return nil }
    trigger.only = page
    return [.object(["when": trigger.value])] + steps.dropFirst()
  }
}

public extension TweakRecipe {
  /// Presses, and waits for, what has the name its card says and nothing else: a selector beside a name could find another
  /// thing once the name is gone.
  var byNameAlone: TweakRecipe {
    func alone(_ part: PageTweakTarget) -> PageTweakTarget {
      var part = part
      if part.role != nil { part.selector = nil }
      return part
    }
    var recipe = self
    recipe.steps = steps.map { step in
      if knownKind == .command, case .press(let target)? = CommandTweakStep(step) { return CommandTweakStep.press(alone(target)).value }
      guard knownKind == .rule, case .when(var trigger)? = RuleTweakStep(step) else { return step }
      trigger.has.part = trigger.has.part.map(alone)
      if let part = trigger.had?.part { trigger.had?.part = alone(part) }
      return RuleTweakStep.when(trigger).value
    }
    return recipe
  }

  /// The editable GitHub preset: "a page that says Open or Draft now says Merged", closed once it's left.
  static func githubPullRequestClose(scope: TweakInferredScope, graceSeconds: Int = 5) -> TweakRecipe? {
    let trigger = GitHubPullRequests.merged(only: scope.pageURL)
    guard scope.whereToApply.site == "github.com", (1...60).contains(graceSeconds),
          scope.target == .site || trigger.thing(scope.pageURL) != nil else { return nil }
    return TweakRecipe(
      name: "Close merged pull requests",
      emoji: "✅",
      kind: .rule,
      scope: scope.whereToApply,
      steps: [RuleTweakStep.when(trigger).value, RuleTweakStep.closeAfterLeaving(seconds: graceSeconds).value]
    )
  }
}
