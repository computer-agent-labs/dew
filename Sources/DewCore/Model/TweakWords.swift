import Foundation

/// What a tweak does, in Dew's own words, from its checked steps: what a person reads before they keep one, never the words
/// of whoever drafted it.
@MainActor
public enum TweakWords {
  /// A line for each step. `workspaceTitle`: the workspace a rule moves pages to; nil when it's gone.
  public static func lines(_ recipe: TweakRecipe, workspaceTitle: (UUID) -> String? = { _ in nil }, commandTitle: (CommandID) -> String?) -> [String] {
    switch recipe.knownKind {
    case .page: recipe.steps.compactMap(PageTweakStep.init).map(line)
    case .command: recipe.steps.compactMap(CommandTweakStep.init).map { line($0, commandTitle: commandTitle) }
    case .rule: recipe.steps.compactMap(RuleTweakStep.init).map { line($0, workspaceTitle: workspaceTitle) }
    case nil: []
    }
  }

  /// Where it works: "On crunchyroll.com, in every workspace", "On github.com, only in Work", "In every workspace".
  public static func place(_ scope: TweakWhere, workspaceTitle: String?) -> String {
    let workspace = scope.workspaceID == nil ? "in every workspace" : "only in \(workspaceTitle ?? "its workspace")"
    return scope.site.map { "On \($0), \(workspace)" } ?? workspace.prefix(1).uppercased() + workspace.dropFirst()
  }

  private static func thing(_ target: PageTweakTarget) -> String { name(target) ?? "one part of the page" }

  /// Its name as the page has it: one without a role isn't looked for, only the selector beside it.
  private static func name(_ target: PageTweakTarget) -> String? { target.role == nil ? nil : target.name.map { "“\($0)”" } }

  private static func line(_ step: PageTweakStep) -> String {
    switch step {
    case .hide(let target): "Hides \(thing(target))"
    case .style(let target, let set): "Changes the \(set.sorted { $0.key < $1.key }.map { "\($0.key.replacingOccurrences(of: "-", with: " ")) (\($0.value))" }.joined(separator: ", ")) of \(thing(target))"
    case .zoom(let level): "Shows pages at \(Int((level * 100).rounded()))%"
    case .dark: "Shows pages in dark colors"
    case .font(let family): "Shows text in \(family)"
    }
  }

  private static func line(_ step: CommandTweakStep, commandTitle: (CommandID) -> String?) -> String {
    switch step {
    case .open(let url, let workspace, let side):
      "Opens \(plain(url))" + (side ? " on the side" : "") + (workspace.map { " in \($0)" } ?? "")
    case .workspace(let name): "Goes to \(name)"
    case .run(let id): commandTitle(id) ?? id.rawValue
    case .press(let target): "Presses \(thing(target))"
    case .ask(let prompt): "Asks Dew: \(prompt)"
    }
  }

  /// "example.com/orders/1?tab=2": all of it but https, and the slash of a site's front page.
  private static func plain(_ url: URL) -> String {
    var text = url.absoluteString
    if text.hasPrefix("https://") { text.removeFirst("https://".count) }
    if url.path() == "/", text.hasSuffix("/"), url.query() == nil, url.fragment() == nil { text.removeLast() }
    return text
  }

  private static func line(_ step: RuleTweakStep, workspaceTitle: (UUID) -> String?) -> String {
    switch step {
    case .when(let trigger): when(trigger)
    case .closeAfterLeaving(let seconds): "Marks the page as done, \(after(seconds))"
    case .moveAfterLeaving(let seconds, let to):
      "Moves the page to \(place(to, workspaceTitle: to.workspaceID.map { workspaceTitle($0) ?? "a workspace that's gone" })), \(after(seconds))"
    case .needsYou: "Shows a card in Dew, or a Mac notification while you're in another app"
    }
  }

  private static func after(_ seconds: Int) -> String { "\(seconds) \("second".pluralize(count: seconds)) after you leave it" }

  /// "the “Done” folder in Work", "the “Done” folder", "Work".
  static func place(_ place: RulePlace, workspaceTitle: String?) -> String {
    [place.folder.map { "the “\($0)” folder" }, workspaceTitle].compactMap { $0 }.joined(separator: " in ")
  }

  /// "When “Order status” changes from “Shipped” to “Delivered” on pages like /orders/".
  private static func when(_ trigger: RuleTrigger) -> String {
    let has = trigger.has, page = trigger.only == nil ? "a page" : "this page"
    let like = trigger.only == nil ? trigger.pages.map { "on pages like \(address($0))" } : nil
    if let had = trigger.had, had.part != has.part || had.text.isEmpty || has.text.isEmpty {
      // From one part to another.
      return "When \(page) that \(shows(had))\(spot(had)) now \(shows(has))\(spot(has))" + (like.map { ", \($0)" } ?? "")
    }
    let news = has.text.isEmpty ? "is" : trigger.had.map { "changes from \(quoted($0.text)) to \(quoted(has.text))" } ?? "says \(quoted(has.text))"
    switch has.part {
    case nil: return "When \(page) \(news)" + (like.map { ", \($0)" } ?? "")
    case GitHubPullRequests.label?:
      // Only a pull request's page has it, so its address says nothing more.
      let whose = trigger.only == nil ? "a pull request" : "this pull request"
      return "When \(whose)'s own label \(news)" + (trigger.pages == GitHubPullRequests.pages ? "" : like.map { ", \($0)" } ?? "")
    case let part?: return "When \(name(part) ?? "one spot") \(news) " + (like ?? "on \(page)")
    }
  }

  private static func quoted(_ words: [String]) -> String { words.map { "“\($0)”" }.joined(separator: " or ") }

  /// "says “Open” or “Draft”", "has “Track order”".
  private static func shows(_ condition: PageCondition) -> String {
    condition.text.isEmpty ? "has \(condition.part.map(thing) ?? "")" : "says \(quoted(condition.text))"
  }

  /// Where on the page it says it: " in “News”".
  private static func spot(_ condition: PageCondition) -> String {
    guard !condition.text.isEmpty, let part = condition.part else { return "" }
    if part == GitHubPullRequests.label { return " on its own label" }
    return name(part).map { " in \($0)" } ?? " in one spot on the page"
  }

  /// "/orders/" for every page under it, "/…/…/pull/123".
  private static func address(_ shape: String) -> String {
    var parts = shape.split(separator: "/").map { $0 == "*" ? "…" : $0 == "#" ? "123" : String($0) }
    if parts.count > 1, parts.last == "…" { parts[parts.count - 1] = "" }
    return "/" + parts.joined(separator: "/")
  }

  /// Why a rule acted on a page, for its message: "“Fix the login bug” says “Merged”".
  public static func reason(_ trigger: RuleTrigger, page title: String) -> String {
    let has = trigger.has, name = title.count > 80 ? title.prefix(79).trimmingCharacters(in: .whitespaces) + "…" : title
    return "“\(name)” " + (has.text.count > 1 ? "says what you wait for" : shows(has))
  }

  /// What a rule tells the person of, for its card's title: "“Changes requested” on github.com".
  public static func news(_ trigger: RuleTrigger, site: String) -> String {
    let has = trigger.has
    return (has.text.isEmpty ? has.part.flatMap(name) ?? "What you wait for" : quoted(has.text)) + " on \(site)"
  }
}
