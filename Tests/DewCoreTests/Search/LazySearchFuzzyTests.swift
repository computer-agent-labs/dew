import XCTest
@testable import DewCore

/// Words typed a letter or two off Dew's own (`LazySearchFuzzy`): its commands, settings and the bar's sites still show,
/// under Search, which searches the text as typed. The tables are a spelling study's 63 queries (45 with typos, 2 of them
/// left to the web search, then 18 written right that a spellchecker would "fix"), and everyday words a letter off Dew's.
@MainActor
final class LazySearchFuzzyTests: XCTestCase {
  var context: PreviewCommandContext!
  var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  private func makeModel() -> LazySearchModel {
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
  }

  /// Typed, and written right.
  static let typos: [(typed: String, right: String)] = [
    ("dakr mode", "dark mode"), ("githbu", "github"), ("yuotube", "youtube"),
    ("netlfix", "netflix"), ("gmial", "gmail"), ("claer history", "clear history"), ("mtue tabs", "mute tabs"),
    ("pirnt page", "print page"), ("relaod", "reload"), ("transalte page", "translate page"),
    ("sumarize page", "summarize page"), ("new worksapce", "new workspace"), ("hindsihgt", "hindsight"),
    ("lock pgae", "lock page"), ("duplicte tab", "duplicate tab"), ("extentions", "extensions"), ("passwrods", "passwords"),
    ("setings", "settings"), ("notifcations", "notifications"), ("pictuer in picture", "picture in picture"),
    ("focsu mode", "focus mode"), ("amazom", "amazon"), ("linkdin", "linkedin"), ("redit", "reddit"),
    ("wikipeida", "wikipedia"), ("instagarm", "instagram"), ("twiter", "twitter"),
    ("recipie for banana bread", "recipe for banana bread"), ("wether tomorrow", "weather tomorrow"),
    ("restuarants near me", "restaurants near me"), ("how to definately fix wifi", "how to definitely fix wifi"),
    ("capitol of australia", "capital of australia"), ("accomodation in lisbon", "accommodation in lisbon"),
    ("seperate tabs", "separate tabs"), ("calender", "calendar"), ("tommorow meetings", "tomorrow meetings"),
    ("shortucts", "shortcuts"), ("thrid party cookies", "third party cookies"), ("animatons", "animations"),
    ("refesh rate", "refresh rate"), ("ask dew agnet", "ask dew agent"), ("snoze tab", "snooze tab"), ("bookmrks", "bookmarks"),
    // Written right in British English: a typo to the bar, which reads Dew's own words in American.
    ("summarise page", "summarize page"),  // lint: spelling-ok a typed British spelling under test
    // Not the study's: a keyword (split screen, the side page's) reached through a swap.
    ("spilt screen", "split screen"),
  ]

  /// Typos the bar leaves to the web search: a word of 4 letters is read loosely only through two neighbors swapped
  /// ("dakr"), as a letter dropped or changed there makes another everyday word too often.
  static let leftToSearch = ["splt screen", "zoon in"]

  /// Written right: only what matches them as typed.
  static let clean = [
    "figma", "vercel dashboard", "pnpm install error", "kubectl get pods", "dew agent", "hindsight", "tldr", "localhost:3000",
    "colour scheme",  // lint: spelling-ok a typed British spelling under test
    "nginx 502", "swiftui navigationstack", "r/swift", "ozempic side effects", "dew settings", "grafana", "obsidian export",
    "notion",
    // Everyday words a letter off one of Dew's ("shop" for show, "made" for mode, "meat" for Meet, "movie" for move).
    "shop", "made", "more", "meat", "test", "idea", "quiz", "pint", "store", "track",
    "cloud", "coach", "glass", "night", "paper", "shelf", "sleep", "smile", "storm", "tower", "water", "window", "winter",
  ]

  /// Dew's own rows: commands, settings, and sites to go to.
  private func dewRows(_ model: LazySearchModel) -> [String] {
    model.flatOptions.compactMap { option in
      switch option.action {
      case .command(let id): return "command \(id.rawValue)"
      case .setting(let key, let value, _): return "setting \(key)=\(value ?? "")"
      case .goTo(let site): return "site \(site)"
      default: return nil
      }
    }
  }

  /// A typo shows one of the rows its right spelling shows (a command, a setting) or the site it names ("gmial" →
  /// gmail.com; here nothing completes in gray, so "gmail" itself lists no site), under Search, which searches the text
  /// as typed; with nothing of Dew's for the right spelling, nothing for the typo either.
  func testATypoShowsWhatItsRightSpellingShowsAndSearchesWhatsTyped() {
    let model = makeModel()
    var wrong: [String] = []
    for (typed, right) in Self.typos {
      model.searchText = right
      let want = Set(dewRows(model))
      model.searchText = typed
      let got = dewRows(model)
      let namesSite = !right.contains(" ") && got.contains { $0.hasPrefix("site ") && $0.split(separator: ".").contains { $0.hasSuffix(right) } }
      if !want.isEmpty || namesSite {
        if want.isDisjoint(with: got), !namesSite { wrong.append("\(typed): wanted one of \(want.sorted()), got \(got)") }
      } else if !got.isEmpty {
        wrong.append("\(typed): wanted none, as \(right), got \(got)")
      }
      XCTAssertEqual(model.flatOptions.first?.action, .search(query: typed), "\(typed): Search first, as typed")
    }
    XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
  }

  /// Written right, nothing loose is added: every command row matches as typed, a setting only as typed, and no site
  /// beyond the one completing ("notion" lists the Notion command, not Allow animations for "motion").
  func testWrittenRightAddsNothingLoose() {
    let model = makeModel()
    for typed in Self.clean + Self.leftToSearch {
      model.searchText = typed
      let query = LazySearchScoring.Query(model.text)
      let exactCommands = Set(model.snapshot.commands.filter {
        LazySearchScoring.commandScore(titleTokens: $0.titleTokens, keywordTokens: $0.tokens, query: query, disabled: false,
                                       priority: $0.row.priority?.rawValue ?? 0) > 0
      }.map(\.id))
      for option in model.flatOptions {
        if case .command(let id) = option.action { XCTAssertTrue(exactCommands.contains(id), "\(typed): \(id.rawValue) as typed") }
      }
      let exactSettings = Set(model.exactSettingRows.map(\.key))
      for option in model.flatOptions {
        if case .setting(let key, _, _) = option.action { XCTAssertTrue(exactSettings.contains(key), "\(typed): \(key) as typed") }
      }
      let sites = model.flatOptions.compactMap { option -> String? in
        if case .goTo(let site) = option.action { return site }
        return nil
      }
      XCTAssertLessThanOrEqual(sites.count, 1, "\(typed): only the site completing, \(sites)")
      if case .search = model.flatOptions.first?.action { XCTAssertEqual(sites, [], "\(typed): no site under Search") }
    }
  }

  func testNearCountsASwapAsOneAndNeverForShortWords() {
    XCTAssertTrue(LazySearchFuzzy.near("dakr", "dark"), "two neighbors swapped count one")
    XCTAssertTrue(LazySearchFuzzy.near("notifcations", "notifications"))
    XCTAssertTrue(LazySearchFuzzy.near("wikipeida", "wikipedia"), "7+ letters: two")
    XCTAssertFalse(LazySearchFuzzy.near("gmial", "email"), "4–6 letters: one")
    XCTAssertFalse(LazySearchFuzzy.near("tba", "tab"), "under 4 letters")
    XCTAssertFalse(LazySearchFuzzy.near("dark", "dark"), "an exact word isn't a typo")
    XCTAssertFalse(LazySearchFuzzy.near("redit", "edit"), "typos keep the first letter")
    XCTAssertTrue(LazySearchFuzzy.near("mdoe", "mode"), "4 letters: a swap")
    XCTAssertFalse(LazySearchFuzzy.near("made", "mode"), "4 letters: no other typo")
    XCTAssertTrue(LazySearchFuzzy.near("spilt", "split", reach: .swap), "a keyword: two neighbors swapped")
    XCTAssertFalse(LazySearchFuzzy.near("bokmark", "bookmark", reach: .swap), "a keyword: no letter dropped")
  }
}
