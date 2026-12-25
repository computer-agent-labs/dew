import XCTest
@testable import DewCore

/// `dew batch`'s steps (`DewBatch`) and `--max-chars` / `--offset` (`DewOutputWindow`).
final class DewBatchTests: XCTestCase {
  private func args(_ text: String) throws -> [[String]] { try DewBatch.parse(text).map(\.args) }

  // MARK: Lines

  func testOneStepPerLineWithBlankLinesAndComments() throws {
    let steps = try DewBatch.parse("""
      # open the fixture
      open http://example.com --wait

        click #go
      dew text --max-chars 200
      """)
    XCTAssertEqual(steps.map(\.args), [["open", "http://example.com", "--wait"], ["click", "#go"], ["text", "--max-chars", "200"]])
    XCTAssertEqual(steps.map(\.line), [2, 4, 5], "a step knows its line, for errors")
  }

  func testAJSONArgumentKeepsItsQuotes() throws {
    XCTAssertEqual(try args(#"tools call add {"text":"one two","note":"x; y"} --tab page"#),
                   [["tools", "call", "add", #"{"text":"one two","note":"x; y"}"#, "--tab", "page"]])
    XCTAssertEqual(try args(#"js ["a b",{"c":"d"}]"#), [["js", #"["a b",{"c":"d"}]"#]])
    XCTAssertEqual(try args(#"js {"a":one}"#), [["js", "{a:one}"]], "not JSON, so it's read as words")
  }

  func testAJSONArgumentEndsOnItsLine() throws {
    let steps = try DewBatch.parse("js {\"a\":1,\n\"b\":2}\nclick #go")
    XCTAssertEqual(steps.map(\.args), [["js", "{a:1,"], ["b:2}"], ["click", "#go"]], "an unclosed { stops at the line end")
    XCTAssertEqual(steps.map(\.line), [1, 2, 3], "and later steps keep their lines")
  }

  func testQuotesAndBackslashes() throws {
    XCTAssertEqual(try args(##"type 'hello world' --into "#q""##), [["type", "hello world", "--into", "#q"]])
    XCTAssertEqual(try args(#"type "say \"hi\" \\ there" it\'s"#), [["type", #"say "hi" \ there"#, "it's"]])
    XCTAssertEqual(try args(#"js "a\nb""#), [["js", #"a\nb"#]], "in double quotes a backslash only escapes what a shell's does")
    XCTAssertEqual(try args("type ''"), [["type", ""]], "an empty quoted word is a word")
    XCTAssertEqual(try args("type a''b"), [["type", "ab"]])
  }

  func testAQuoteSpansLinesAndABackslashCarriesOn() throws {
    let steps = try DewBatch.parse("js 'const a = 1\nreturn a'\nclick \\\n  #go\ntext")
    XCTAssertEqual(steps.map(\.args), [["js", "const a = 1\nreturn a"], ["click", "#go"], ["text"]])
    XCTAssertEqual(steps.map(\.line), [1, 3, 5])
  }

  func testCRLFLines() throws {
    XCTAssertEqual(try args("open x\r\nclick #go\r\n"), [["open", "x"], ["click", "#go"]])
  }

  func testAHashOnItsOwnStartsACommentAndHashWordsAreText() throws {
    XCTAssertEqual(try args("click #go  # the button\ntype hello # say hi\nopen https://x.com/#top #\nclick a#b"),
                   [["click", "#go"], ["type", "hello"], ["open", "https://x.com/#top"], ["click", "a#b"]])
    XCTAssertEqual(try args("type '# quoted' \"#\" \\#"), [["type", "# quoted", "#", "#"]], "quoted or escaped, it's text")
    XCTAssertEqual(try args("click #go #the-button"), [["click", "#go", "#the-button"]], "a word that starts with # is text")
    XCTAssertEqual(try args("type 'a' # it's 'unclosed\ntext"), [["type", "a"], ["text"]], "what's in a comment isn't read")
  }

  func testUnclosedQuoteSaysWhere() {
    XCTAssertThrowsError(try DewBatch.parse("open x\ntype 'oops\nclick #go")) {
      XCTAssertEqual($0 as? DewBatch.ParseError, .unclosedQuote(line: 2))
    }
  }

  func testWhatAShellWouldDoIsRefusedNotPassedOn() {
    for text in ["click #a; click #b", "text | head", "text > out.txt", "click #a && click #b", "type `date`", "open x &"] {
      XCTAssertThrowsError(try DewBatch.parse(text), text) {
        guard case .shellSyntax = $0 as? DewBatch.ParseError else { return XCTFail("\(text): \($0)") }
      }
    }
    for text in ["type $HOME", "type \"$HOME\"", "type ${X}", "js $(cat a.js)", "type \"`x`\""] {
      XCTAssertThrowsError(try DewBatch.parse(text), text)
    }
    XCTAssertEqual(try args("type 'a; b | $HOME > c'"), [["type", "a; b | $HOME > c"]], "quoted, they're text")
    XCTAssertEqual(try args("type 5$ \"$\" 'x'"), [["type", "5$", "$", "x"]], "a $ a shell leaves alone is text")
  }

  func testAStepStartsWithItsCommand() {
    XCTAssertThrowsError(try DewBatch.parse("--json text")) {
      guard case .optionBeforeCommand(_, "--json") = $0 as? DewBatch.ParseError else { return XCTFail("\($0)") }
    }
    XCTAssertThrowsError(try DewBatch.parse("dew --profile x text"))
  }

  func testNothingIsAnError() {
    for text in ["", "  \n# only a comment\n", "dew"] {
      XCTAssertThrowsError(try DewBatch.parse(text), text) { XCTAssertEqual($0 as? DewBatch.ParseError, .empty) }
    }
  }

  func testTooManySteps() {
    XCTAssertThrowsError(try DewBatch.parse(String(repeating: "status\n", count: DewBatch.maxSteps + 1))) {
      XCTAssertEqual($0 as? DewBatch.ParseError, .tooMany(DewBatch.maxSteps + 1))
    }
  }

  // MARK: JSON

  func testJSONLinesMixWithWords() throws {
    let steps = try DewBatch.parse("""
      {"args": ["open", "http://example.com"]}
      click #go
      ["type", "it's $5; \\"really\\""]
      """)
    XCTAssertEqual(steps.map(\.args), [["open", "http://example.com"], ["click", "#go"], ["type", #"it's $5; "really""#]])
    XCTAssertEqual(steps.map(\.line), [1, 2, 3])
  }

  func testOneJSONArrayOfSteps() throws {
    let steps = try DewBatch.parse(##"[["open", "x"], {"args": ["click", "#go"]}, ["text"]]"##)
    XCTAssertEqual(steps.map(\.args), [["open", "x"], ["click", "#go"], ["text"]])
    XCTAssertEqual(steps.map(\.line), [nil, nil, nil])
    XCTAssertEqual(try args(##"["click", "#go"]"##), [["click", "#go"]], "a lone array of words is one step")
  }

  func testBadJSONSaysWhere() {
    for text in ["open x\n{\"args\": [\"click\"", "{\"args\": \"click\"}", "{\"argv\": [\"click\"]}", "[1, 2]", "{}"] {
      XCTAssertThrowsError(try DewBatch.parse(text), text) {
        guard case .json = $0 as? DewBatch.ParseError else { return XCTFail("\(text): \($0)") }
      }
    }
    XCTAssertThrowsError(try DewBatch.parse(#"[["open", "x"], "click"]"#)) {
      XCTAssertEqual(($0 as? DewBatch.ParseError).map { "\($0)" }?.hasPrefix("step 2:"), true, "a JSON array's step by its number")
    }
  }

  func testDisplayQuotesOnlyWhereNeeded() {
    XCTAssertEqual(DewBatch.display(["click", "#go", "--tab", "2"]), "click #go --tab 2")
    XCTAssertEqual(DewBatch.display(["type", "it's here", ""]), #"type 'it'\''s here' ''"#)
    XCTAssertEqual(DewBatch.display(["type", "#", "#go"]), "type '#' #go")
    XCTAssertEqual(try DewBatch.parse(DewBatch.display(["type", "it's here", "", "a b", "#", "#go"])).map(\.args),
                   [["type", "it's here", "", "a b", "#", "#go"]], "what it shows reads back")
  }

  // MARK: Stopping

  private func ran(_ codes: Int32...) -> [DewBatch.Ran] {
    codes.enumerated().map { DewBatch.Ran(number: $0.offset + 1, args: ["step\($0.offset + 1)"], exitCode: $0.element) }
  }

  func testTheFirstFailureStopsUnlessKeepGoing() {
    XCTAssertFalse(DewBatch.stops(after: 0, keepGoing: false))
    for code: Int32 in [1, 2, 3, 6] {
      XCTAssertTrue(DewBatch.stops(after: code, keepGoing: false), "exit \(code)")
      XCTAssertFalse(DewBatch.stops(after: code, keepGoing: true), "exit \(code) with --keep-going")
    }
  }

  func testWhatNeedsThePersonStopsEvenWithKeepGoing() {
    for code: Int32 in [4, 5, 7, 8, 10, 12, 14, 15, 18] { XCTAssertTrue(DewBatch.stops(after: code, keepGoing: true), "exit \(code)") }
    XCTAssertFalse(DewBatch.stops(after: 17, keepGoing: true), "a menu refused: the agent can pick from it or run its command")
    XCTAssertFalse(DewBatch.exitsThatStop.contains(9), "no command gives 9")
    XCTAssertFalse(DewBatch.stops(after: 13, keepGoing: true), "nothing new picked isn't the person's answer")
    XCTAssertFalse(DewBatch.stops(after: 11, keepGoing: true), "Can't is the person's answer, given: what comes next is the agent's call")
  }

  func testTheExitStatusIsTheFirstFailingStepsOwn() {
    XCTAssertEqual(DewBatch.exitCode(ran(0, 0), stop: nil), 0)
    XCTAssertEqual(DewBatch.exitCode(ran(0, 6, 1), stop: nil), 6, "not the step's number")
    XCTAssertEqual(DewBatch.exitCode(ran(0), stop: ("switched off", 4)), 4, "else why it stopped")
  }

  func testTheSummarySaysWhichAndWhatsLeft() {
    XCTAssertNil(DewBatch.problem(ran(0, 0), of: 2, stop: nil, keepGoing: false))
    XCTAssertEqual(DewBatch.problem(ran(0, 1), of: 4, stop: nil, keepGoing: false),
                   "step 2 of 4 failed (exit 1): step2; 2 of 4 not run (--keep-going runs the rest)")
    XCTAssertEqual(DewBatch.problem(ran(1, 0, 1), of: 3, stop: nil, keepGoing: true), "steps 1, 3 of 3 failed (the first with exit 1)")
    XCTAssertEqual(DewBatch.problem(ran(0, 8), of: 3, stop: nil, keepGoing: true),
                   "step 2 of 3 failed (exit 8): step2; 1 of 3 not run (that needs the person, so the batch stopped)")
    XCTAssertEqual(DewBatch.problem(ran(0, 7), of: 3, stop: nil, keepGoing: false),
                   "step 2 of 3 failed (exit 7): step2; 1 of 3 not run (that needs the person, so the batch stopped)",
                   "no --keep-going hint where it wouldn't help")
    XCTAssertEqual(DewBatch.problem(ran(0), of: 3, stop: ("control from the command line was turned off in Dew", 4), keepGoing: false),
                   "2 of 3 not run (control from the command line was turned off in Dew, so the batch stopped)")
    XCTAssertEqual(DewBatch.problem(ran(0, 6), of: 3, stop: ("its time ran out", 6), keepGoing: true),
                   "step 2 of 3 failed (exit 6): step2; 1 of 3 not run (its time ran out, so the batch stopped)")
  }

  // MARK: --max-chars and --offset

  private func window(_ argv: [String]) throws -> DewOutputWindow? { try DewOutputWindow(DewArguments(parsing: argv)) }

  func testNoOptionsNoWindow() throws {
    XCTAssertNil(try window(["--tab", "2"]))
  }

  func testCutAndTheNoteForTheRest() throws {
    let cut = try XCTUnwrap(try window(["--max-chars", "4"])).cut("abcdefghij")
    XCTAssertEqual(cut, DewOutputWindow.Cut(content: "abcd", offset: 0, total: 10, more: 6))
    XCTAssertEqual(cut.nextOffset, 4)
    XCTAssertEqual(cut.note, "truncated: 6 more chars, use --offset 4")
    let next = try XCTUnwrap(try window(["--max-chars", "4", "--offset", "4"])).cut("abcdefghij")
    XCTAssertEqual(next.content, "efgh")
    XCTAssertEqual(next.note, "truncated: 2 more chars, use --offset 8")
    let last = try XCTUnwrap(try window(["--max-chars=4", "--offset=8"])).cut("abcdefghij")
    XCTAssertEqual(last.content, "ij")
    XCTAssertNil(last.nextOffset)
    XCTAssertNil(last.note, "nothing more, no note")
  }

  func testOffsetAloneReadsToTheEnd() throws {
    let cut = try XCTUnwrap(try window(["--offset", "7"])).cut("abcdefghij")
    XCTAssertEqual(cut.content, "hij")
    XCTAssertEqual(cut.more, 0)
  }

  func testPartsJoinedAreTheWhole() throws {
    let text = "naïve 👩‍👩‍👧 café\nline two 🇫🇷 end"
    var offset = 0, joined = ""
    while true {
      let cut = try DewOutputWindow(maxChars: 3, offset: offset).cut(text)
      joined += cut.content
      guard let next = cut.nextOffset else { break }
      offset = next
    }
    XCTAssertEqual(joined, text, "a cut never splits a character a person sees as one")
  }

  func testAtTheEndIsEmptyPastItIsAnError() throws {
    XCTAssertEqual(try DewOutputWindow(maxChars: 5, offset: 3).cut("abc").content, "")
    XCTAssertThrowsError(try DewOutputWindow(offset: 4).cut("abc")) {
      XCTAssertEqual($0 as? DewOutputWindow.Problem, .pastEnd(offset: 4, total: 3))
      XCTAssertEqual(($0 as? DewOutputWindow.Problem)?.isUsage, false)
    }
  }

  func testBadNumbersAreUsageErrors() {
    for argv in [["--max-chars", "0"], ["--max-chars", "-3"], ["--max-chars", "2.5"], ["--max-chars", "nan"], ["--max-chars", "1e300"],
                 ["--offset", "-1"], ["--offset", "x"]] {
      XCTAssertThrowsError(try window(argv), "\(argv)") { XCTAssertEqual(($0 as? DewOutputWindow.Problem)?.isUsage, true) }
    }
    XCTAssertThrowsError(try DewArguments(parsing: ["--max-chars"]), "it needs a value")
  }

  func testKeepGoingIsASwitch() throws {
    XCTAssertTrue(try DewArguments(parsing: ["--keep-going", "steps"]).has("keep-going"))
  }
}
