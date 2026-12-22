import XCTest
@testable import DewCore

/// A problem report's `settings.json`: every setting is in it, and nothing the person wrote or named is.
@MainActor
final class ReportSettingsTests: XCTestCase {
  /// Every `dew settings` key, read from the settings themselves, so a setting added later is in reports too; a folder,
  /// an address, the person's own text and their Site Search keywords go only as whether they're set, or how many.
  func testEverySettingIsInTheFileAndNothingThePersonWroteIs() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    context.downloadsFolder = URL(fileURLWithPath: "/Users/jane-doe/Work/Invoices", isDirectory: true)
    env.settings.settings.preferredSearchEngine = SearchEngine(rawValue: "https://search.jane-doe.example/?q=%s")
    _ = try DewSettings.setItem("site-search", "janeswiki", to: "https://wiki.jane-doe.example/?q=%s", env: env)

    let values = ReportSettings.values(env: env)
    XCTAssertEqual(Set(values.keys), Set(DewSettings.all.filter { $0.cardOnly == nil }.map(\.key)), "all but the ones only the person sees")
    XCTAssertEqual(values["downloads-folder"], .text("set"))
    XCTAssertEqual(values["theme-colors"], .text("default"), "Dew's own colors, named by their fixed word")
    XCTAssertEqual(values["search-engine"], .text("set"))
    XCTAssertEqual(values["site-search"], .count(1))
    // Switches and choices go as they are.
    for setting in DewSettings.all where setting.cardOnly == nil {
      switch setting.kind {
      case .bool: XCTAssertEqual(values[setting.key], .bool(setting.get(env) == "true"), setting.key)
      case .choice: XCTAssertEqual(values[setting.key], .text(setting.get(env)), setting.key)
      case .text, .list: break
      }
    }

    let file = try XCTUnwrap(ReportSettings.attachment(settings: values))
    XCTAssertEqual(file.kind, .health, "a kind every server takes")
    XCTAssertEqual(file.name, "settings.json")
    let text = try XCTUnwrap(file.text)
    for personal in ["jane", "Invoices", "wiki"] { XCTAssertFalse(text.contains(personal), personal) }
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    XCTAssertEqual(Set(json.keys), ["settings"])
    XCTAssertLessThan(file.bytes, 8_000, "a few KB")

    context.downloadsFolder = nil
    XCTAssertEqual(ReportSettings.values(env: env)["downloads-folder"], .text("ask"), "asking each time, named by its word")
  }

  /// What a setting may send goes by its kind, whatever it is: a switch or a choice as it is, text only whether it's set
  /// (or a fixed word its setting declares for an exact value of Dew's own), a list only how many items it has. A list of
  /// sites (a future site-access setting, say) is a count, and its items are never read as text.
  func testWhatASettingSendsGoesByItsKindAlone() {
    let ask = ["ask": "ask"]
    let rows: [(kind: DewSetting.Kind, value: String, items: Int, words: [String: String], expected: ReportSettings.Value)] = [
      (.bool, "false", 0, [:], .bool(false)),
      (.choice(["1h", "12h"]), "12h", 0, [:], .text("12h")),
      (.text, "https://search.example/?q=%s", 0, [:], .text("set")),
      (.text, "/Users/jane/Downloads", 0, ask, .text("set")),
      (.text, "ask", 0, ask, .text("ask")),
      (.text, "ask ", 0, ask, .text("set")),
      (.text, "Put my bank pages in Money", 0, [:], .text("set")),
      (.text, " ", 0, [:], .text("none")),
      (.list, "bank.example.com allow\nmail.example.com allow", 2, [:], .count(2)),
    ]
    for row in rows {
      var readText = false
      let sent = ReportSettings.reported(kind: row.kind, value: { readText = true; return row.value }, items: { row.items },
                                         words: row.words)
      XCTAssertEqual(sent, row.expected, "\(row.kind) \(row.value)")
      if case .list = row.kind { XCTAssertFalse(readText, "a list's items are counted, never read as text") }
    }
  }
}
