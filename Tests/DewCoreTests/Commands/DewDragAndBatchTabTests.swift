import XCTest
@testable import DewCore

/// `dew batch --tab` (`DewBatchPage`), and `dew drag`'s ends and path (`DewDrag`).
final class DewDragAndBatchTabTests: XCTestCase {
  // MARK: batch --tab

  private func step(_ argv: [String], takesTab: Bool = true) -> [String] {
    DewBatchPage.step(argv, page: "a1b2c3d4", command: argv[0], takesTab: takesTab)
  }

  func testTheBatchsPageGoesToEveryStepThatNamesNone() {
    XCTAssertEqual(step(["click", "@3"]), ["click", "--tab", "a1b2c3d4", "@3"])
    XCTAssertEqual(step(["key", "ctrl+a"]), ["key", "--tab", "a1b2c3d4", "ctrl+a"], "a key goes to the batch's page, not the one in front")
    XCTAssertEqual(step(["type", "--", "--5"]), ["type", "--tab", "a1b2c3d4", "--", "--5"], "before a `--`, so text stays text")
    XCTAssertEqual(step(["screenshot", "--page"]), ["screenshot", "--tab", "a1b2c3d4", "--page"])
  }

  func testAStepsOwnPageWins() {
    for own in [["click", "@3", "--tab", "2"], ["click", "@3", "-t", "2"], ["click", "@3", "--tab=2"]] {
      XCTAssertEqual(step(own), own, own.joined(separator: " "))
    }
  }

  func testStepsThatNameAnotherTargetOrTakeNoPageAreLeftAlone() {
    XCTAssertEqual(step(["screenshot"]), ["screenshot"], "a window screenshot stays one")
    XCTAssertEqual(step(["screenshot", "--window", "2"]), ["screenshot", "--window", "2"])
    XCTAssertEqual(step(["run", "reload"]), ["run", "reload"], "run's --tab is only for commands that act on a page")
    XCTAssertEqual(step(["run", "newTab", "--workspace", "2"]), ["run", "newTab", "--workspace", "2"])
    XCTAssertEqual(step(["point", "--ui", "sidebar"]), ["point", "--ui", "sidebar"])
    XCTAssertEqual(step(["tabs"], takesTab: false), ["tabs"])
    XCTAssertEqual(step(["open", "example.com"], takesTab: false), ["open", "example.com"])
    XCTAssertEqual(step(["click", "--sumbit"]), ["click", "--sumbit"], "a step that doesn't parse keeps its own error")
    XCTAssertEqual(step(["close"]), ["close", "--tab", "a1b2c3d4"], "bare close forwards the batch's page")
    XCTAssertEqual(step(["tab"]), ["tab", "--tab", "a1b2c3d4"], "bare tab forwards the batch's page")
    XCTAssertEqual(step(["close", "other123"]), ["close", "other123"], "close with a positional page keeps its own target")
    XCTAssertEqual(step(["tab", "rename", "other123", "Work"]), ["tab", "rename", "other123", "Work"], "tab subcommand keeps its own arguments")
  }

  func testBatchObservationUsesTheLastChangingStepsPage() {
    let changing: Set<String> = ["click", "type", "open", "go"]
    let aliases = ["tap": "click"]
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["sleep", "0.5"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .page("a1b2c3d4"), "a trailing sleep observes the batch's page, not the front page"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["tap", "--tab", "11111111", "@1"], ["text", "--tab", "22222222"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .page("11111111"), "a trailing read on another tab still observes the last changed tab"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "11111111", "@1"], ["click", "--tab", "22222222", "@2"], ["sleep", "1"]],
                               batchPage: "11111111", changing: changing, aliases: aliases),
      .page("22222222")
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["open", "https://example.com"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .page(nil), "open does not fall back to the batch's --tab"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["go", "b2b2b2b2"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .page("b2b2b2b2"), "go observes the page it switched to, not the batch's --tab"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["close", "a1b2c3d4"], ["tabs"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .skip, "closing the changed page later in the batch skips post-batch observation"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["open", "--background", "https://example.com"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases, openedTabs: [1: "c3c3c3c3"]),
      .page("c3c3c3c3"), "open --background observes the opened page's returned id"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["open", "https://example.com"], ["text"], ["close"], ["tabs"]],
                               batchPage: nil, changing: changing, aliases: aliases, openedTabs: [0: "c3c3c3c3"]),
      .skip, "a bare close after a foreground open closes the opened page and skips observation"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["open", "--background", "https://example.com"], ["close"], ["tabs"]],
                               batchPage: nil, changing: changing, aliases: aliases, openedTabs: [0: "c3c3c3c3"]),
      .page("c3c3c3c3"), "a bare close after open --background closes the front page, not the new background one"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["go", "b2b2b2b2"], ["close"], ["tabs"]],
                               batchPage: nil, changing: changing, aliases: aliases),
      .skip, "a bare close after go closes the switched-to front page and skips observation"
    )
    for alias in ["active", "current", "focused"] {
      XCTAssertEqual(
        DewBatchPage.observation([["open", "https://example.com"], ["close", alias], ["tabs"]],
                                 batchPage: nil, changing: changing, aliases: aliases, openedTabs: [0: "c3c3c3c3"]),
        .skip, "close \(alias) closes the opened front page and skips observation"
      )
    }
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "active", "@1"], ["close"], ["tabs"]],
                               batchPage: nil, changing: changing, aliases: aliases),
      .skip, "bare close after a click targeting active skips observation"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["close", "other123", "a1b2c3d4"], ["tabs"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .skip, "closing multiple pages including the changed one skips observation"
    )
    XCTAssertEqual(
      DewBatchPage.observation([["click", "--tab", "a1b2c3d4", "@1"], ["close", "other123"], ["tabs"]],
                               batchPage: "a1b2c3d4", changing: changing, aliases: aliases),
      .page("a1b2c3d4"), "closing another page still observes the changed page"
    )
  }

  // MARK: drag

  func testADragHasTwoEnds() throws {
    XCTAssertEqual(try DewDrag.ends(["@3", "@9"]), DewDrag.Ends(from: "@3", to: "@9"))
    XCTAssertEqual(try DewDrag.ends(["#row-1 .handle", "120,480"]), DewDrag.Ends(from: "#row-1 .handle", to: "120,480"))
    XCTAssertEqual(try DewDrag.ends(["text=Lunch", "text=Taxi"]), DewDrag.Ends(from: "text=Lunch", to: "text=Taxi"))
    XCTAssertThrowsError(try DewDrag.ends(["@3"])) { XCTAssertEqual($0 as? DewDrag.Problem, .count(1)) }
    XCTAssertThrowsError(try DewDrag.ends([])) { XCTAssertEqual($0 as? DewDrag.Problem, .count(0)) }
    XCTAssertThrowsError(try DewDrag.ends(["#a", "#b", "#c"])) {
      XCTAssertTrue("\($0)".contains("in quotes"), "three words: likely a selector with spaces, unquoted")
    }
    XCTAssertThrowsError(try DewDrag.ends(["@3", " "])) { XCTAssertEqual($0 as? DewDrag.Problem, .empty) }
    XCTAssertThrowsError(try DewDrag.ends(["nan,1", "@4"])) { XCTAssertEqual($0 as? DewDrag.Problem, .unusablePoint("nan,1")) }
    for bad in ["@0", "@x", "@-2"] {
      XCTAssertThrowsError(try DewDrag.ends([bad, "@4"]), bad) { XCTAssertEqual($0 as? DewDrag.Problem, .notARef(bad)) }
    }
  }

  func testADragsOptionsAreOnesDewReads() throws {
    let args = try DewArguments(parsing: ["@3", "@9", "--tab", "2", "--in-place", "--settled", "--timeout", "5"])
    XCTAssertEqual(args.positionals, ["@3", "@9"])
    XCTAssertEqual(args[option: "tab"], "2")
    let options = Set(DewCatalog.options(inUsage: DewDrag.usage, valueOptions: DewArguments.valueOptions,
                                         switchOptions: DewArguments.switchOptions).map(\.name))
    XCTAssertEqual(options, ["tab", "in-place", "settled", "timeout"])
    XCTAssertTrue(options.isSubset(of: DewArguments.valueOptions.union(DewArguments.switchOptions)), "each is parsed, none refused")
    XCTAssertTrue(DewCatalog.takesArguments(usage: DewDrag.usage))
  }

  func testADragAndAFillActOnACopyOfThePersonsPageAsAClickDoes() {
    XCTAssertTrue(AgentPageCopy.acts("drag", DewArguments(positionals: ["@1", "@2"], options: [:], switches: [])))
    XCTAssertTrue(AgentPageCopy.acts("fill", DewArguments(positionals: ["#email", "a@b.c"], options: [:], switches: [])))
  }

  func testThePointerMovesInEvenStepsAndEndsWhereItLetsGo() {
    let path = DewDrag.path(from: (100, 200), to: (100, 440))
    XCTAssertEqual(path.count, DewDrag.steps)
    XCTAssertEqual(path.last?.x, 100)
    XCTAssertEqual(path.last?.y, 440, "the release is where the drop was found")
    XCTAssertEqual(path.first?.y ?? 0, 220, accuracy: 1e-9, "the first move is past a page's few-pixel start")
    for (a, b) in zip(path, path.dropFirst()) { XCTAssertEqual(b.y - a.y, 20, accuracy: 1e-9, "even steps") }
    XCTAssertEqual(DewDrag.path(from: (0, 0), to: (5, 5), steps: 0).count, 1, "always at least the move onto the drop")
  }
}
