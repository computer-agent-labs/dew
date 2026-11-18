import XCTest
@testable import DewCore

/// Dew's Acknowledgements page (`dew://acknowledgements`): the build's licence file read back, its filter, and the
/// currency rates' sources as the page lists them.
final class AcknowledgementsTests: XCTestCase {
  private let json = """
    {"version":1,"sections":[
     {"id":"dew","title":"Dew's components","entries":[
      {"name":"Sparkle","version":"2.10.0","license":"MIT","homepage":"https://github.com/sparkle-project/Sparkle","texts":[0]},
      {"name":"Public Suffix List","license":"MPL-2.0","note":"Unchanged.","texts":[1]}]},
     {"id":"chromium","title":"Chromium","source":"https://source.chromium.org/chromium","entries":[
      {"name":"ffmpeg","homepage":"https://ffmpeg.org/","texts":[2]},
      {"name":"Café library","texts":[0,2]}]}],
     "texts":["MIT text","MPL text","LGPL text"]}
    """

  private func data() throws -> Acknowledgements {
    try JSONDecoder().decode(Acknowledgements.self, from: Data(json.utf8))
  }

  func testTheBuildsFileReadsBack() throws {
    // As scripts/generate-acknowledgements.py writes it: raw DEFLATE of the JSON (Foundation's `.zlib`).
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("acknowledgements-\(UUID().uuidString).deflate")
    defer { try? FileManager.default.removeItem(at: file) }
    try ((Data(json.utf8) as NSData).compressed(using: .zlib) as Data).write(to: file)
    let read = try Acknowledgements.load(file)
    XCTAssertEqual(read.sections.map(\.id), ["dew", "chromium"])
    XCTAssertEqual(read.sections[1].source, "https://source.chromium.org/chromium")
    XCTAssertEqual(read.sections[0].entries.map(\.id), ["dew/0", "dew/1"], "unique on the page")
    XCTAssertEqual(read.sections[1].entries.map(\.id), ["chromium/0", "chromium/1"])
    XCTAssertEqual(read.texts(of: read.sections[1].entries[1]), ["MIT text", "LGPL text"], "texts kept once, shared")
    XCTAssertEqual(read.sections[0].entries[0].subtitle, "2.10.0 · MIT")
    XCTAssertEqual(read.sections[1].entries[0].subtitle, "", "Chromium's components name no version or licence")
    XCTAssertNil(Acknowledgements.bundled(Bundle(for: Self.self)), "a bundle without the file has none")
    XCTAssertThrowsError(try Acknowledgements.load(file.appendingPathExtension("missing")))
  }

  func testTheFilterKeepsMatchingRowsAndDropsEmptySections() throws {
    let data = try data()
    XCTAssertEqual(data.filtered("").map(\.entries.count), [2, 2], "no filter: everything")
    XCTAssertEqual(data.filtered("  ").map(\.entries.count), [2, 2])
    XCTAssertEqual(data.filtered("ffmpeg").map(\.id), ["chromium"], "Dew's section, with nothing, goes")
    XCTAssertEqual(data.filtered("ffmpeg").first?.entries.map(\.name), ["ffmpeg"])
    XCTAssertEqual(data.filtered("mpl").first?.entries.map(\.name), ["Public Suffix List"], "by licence")
    XCTAssertEqual(data.filtered("2.10").first?.entries.map(\.name), ["Sparkle"], "by version")
    XCTAssertEqual(data.filtered("CAFE lib").first?.entries.map(\.name), ["Café library"], "every word, case and accents ignored")
    XCTAssertEqual(data.filtered("cafe ffmpeg"), [], "every word in the one row")
    XCTAssertEqual(data.filtered("ffmpeg").first?.entries.first?.id, "chromium/0", "a row keeps its id when filtered")
  }

  // MARK: Long licences, in pieces

  /// Pieces put back together, each after its separator, are the text.
  private func joined(_ chunks: [Acknowledgements.Chunk]) -> String { chunks.map { $0.separator + $0.text }.joined() }

  func testALongLicenceComesInPiecesThatGoBackTogether() {
    // As long as ScreenAI's (721,000 characters): paragraphs of lines, some lines longer than a piece.
    var paragraphs: [String] = []
    for p in 0..<600 {
      // Every 50th paragraph runs past a piece (120 lines): it comes by its lines.
      let lines = (0..<(p % 50 == 1 ? 120 : p % 40 + 1)).map { "Line \($0) of paragraph \(p): Permission is hereby granted, free of charge." }
      paragraphs.append(p % 97 == 0 ? String(repeating: "x", count: 9_500) : lines.joined(separator: "\n"))
    }
    let text = paragraphs.joined(separator: "\n\n")
    let chunks = Acknowledgements.chunks(text)
    XCTAssertEqual(joined(chunks), text, "nothing lost or added")
    XCTAssert(chunks.allSatisfy { $0.text.utf16.count <= 4000 }, "no piece longer than 4,000")
    XCTAssert(chunks.count < text.utf16.count / 2000, "pieces filled, not one per paragraph: \(chunks.count)")
    XCTAssertEqual(chunks.first?.separator, "", "the first starts the text")
    XCTAssert(chunks.contains { $0.separator == "\n\n" } && chunks.contains { $0.separator == "\n" } && chunks.dropFirst().contains { $0.separator == "" },
              "between paragraphs, between lines, and inside a line cut short")
  }

  func testShortTextsAndEdges() {
    XCTAssertEqual(Acknowledgements.chunks("MIT text"), [.init(text: "MIT text", separator: "", startsText: false)], "a short one is one piece")
    XCTAssertEqual(Acknowledgements.chunks("a\n\nb", limit: 100).count, 1, "paragraphs together while they fit")
    XCTAssertEqual(Acknowledgements.chunks("aaaa\n\nbbbb", limit: 6).map(\.text), ["aaaa", "bbbb"], "a paragraph that doesn't fit starts a piece")
    XCTAssertEqual(Acknowledgements.chunks("aaaa\n\nbbbb", limit: 6).map(\.separator), ["", "\n\n"])
    for text in ["", "\n\n\n\nx\n", String(repeating: "é👍🏽", count: 5_000), String(repeating: "line\n", count: 2_000), "a\n\n\n\n\nb"] {
      let chunks = Acknowledgements.chunks(text, limit: 100)
      XCTAssertEqual(joined(chunks), text)
      XCTAssert(chunks.allSatisfy { $0.text.utf16.count <= 100 })
    }
    // Windows line ends read as plain ones: no piece ends in a stray "\r".
    XCTAssertEqual(joined(Acknowledgements.chunks("a\r\nb\r\n\r\nc", limit: 3)), "a\nb\n\nc")
    XCTAssert(Acknowledgements.chunks(String(repeating: "word\r\n", count: 500), limit: 50).allSatisfy { !$0.text.unicodeScalars.contains("\r") })
    // A cut never splits a character: 👍🏽 is four UTF-16 units.
    let emoji = Acknowledgements.chunks(String(repeating: "👍🏽", count: 100), limit: 10)
    XCTAssert(emoji.allSatisfy { $0.text.allSatisfy { $0 == "👍🏽" } && $0.text.utf16.count <= 10 })
  }

  func testAnEntrysTextsEachStartTheirPieces() throws {
    let data = try data()
    let chunks = data.chunks(of: data.sections[1].entries[1], limit: 100)
    XCTAssertEqual(chunks.map(\.text), ["MIT text", "LGPL text"])
    XCTAssertEqual(chunks.map(\.startsText), [true, true], "each of its texts starts its own")
  }

  // MARK: Currency rates

  private let rates = CurrencyRates(
    source: "ecb", sourceName: "European Central Bank",
    sourceURL: "https://www.ecb.europa.eu/stats/policy_and_exchange_rates/euro_reference_exchange_rates/html/index.en.html",
    date: "2026-11-12", base: "EUR", rates: ["USD": 1.08, "GBP": 0.84, "JPY": 165], fetchedAt: 0,
    extraRates: ["AED": 3.97, "XOF": 655.957, "KZT": 585, "TWD": 35, "ARS": 1650],
    currencySources: ["AED": "peg:AED", "XOF": "peg:XOF", "KZT": "nbk", "TWD": "hmrc", "ARS": "hmrc"],
    sources: [
      "peg:AED": .init(name: "the Central Bank of the UAE's peg of 3.6725 AED to the US dollar", url: "https://www.centralbank.ae/",
                       date: "2026-11-12", cadence: "fixed", viaEcb: true),
      "peg:XOF": .init(name: "the BCEAO's peg of 655.957 XOF to the euro", url: "javascript:alert(1)", date: "2026-11-12",
                       cadence: "fixed", viaEcb: false),
      "nbk": .init(name: "the National Bank of Kazakhstan", url: "https://nationalbank.kz/en/page/data-usage-terms", date: "2026-11-12",
                   cadence: "daily", viaEcb: true),
      "hmrc": .init(name: "HMRC's monthly exchange rates", url: "https://www.trade-tariff.service.gov.uk/exchange_rates", date: "2026-11-01",
                    cadence: "monthly", viaEcb: false,
                    notice: "Contains public sector information licensed under the Open Government Licence v3.0.",
                    licenseURL: "https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/"),
      "unused": .init(name: "a source no currency comes from", date: "2026-11-12"),
    ])

  func testTheRatesSourcesAreTheTablesOwnWithWhatTheirTermsAsk() throws {
    let page = CurrencyAcknowledgements(rates)
    XCTAssertEqual(page.sources.map(\.id), ["ecb", "hmrc", "nbk"], "the table's own first, then the others; none with no currency")
    let ecb = try XCTUnwrap(page.sources.first)
    XCTAssertEqual(ecb.name, "European Central Bank")
    XCTAssertEqual(ecb.currencies, ["GBP", "JPY", "USD"])
    XCTAssertEqual(ecb.terms, CurrencyAcknowledgements.ecbTerms, "its terms: cited accurately, modified figures said to be")
    XCTAssertEqual(ecb.lines, ["The ECB publishes its reference rates for information purposes only. Dew calculates its conversions from them."])
    let hmrc = try XCTUnwrap(page.sources.first { $0.id == "hmrc" })
    XCTAssertEqual(hmrc.name, "HMRC's monthly exchange rates")
    XCTAssertEqual(hmrc.currencies, ["ARS", "TWD"])
    XCTAssertEqual(hmrc.notice, "Contains public sector information licensed under the Open Government Licence v3.0.", "OGL's statement")
    XCTAssertEqual(hmrc.licence?.absoluteString, "https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/")
    XCTAssertEqual(hmrc.licenceName, "Open Government Licence v3.0")
    XCTAssertEqual(hmrc.lines, ["HMRC doesn't endorse Dew or its use of the rates."], "OGL: no implied endorsement")
    let nbk = try XCTUnwrap(page.sources.first { $0.id == "nbk" })
    XCTAssertEqual(nbk.name, "The National Bank of Kazakhstan", "capitalised as a heading")
    XCTAssertNil(nbk.page, "its page is its data-usage terms")
    XCTAssertEqual(nbk.terms?.absoluteString, "https://nationalbank.kz/en/page/data-usage-terms")
    XCTAssertEqual(page.pegs.map(\.name), ["The BCEAO's peg of 655.957 XOF to the euro",
                                           "The Central Bank of the UAE's peg of 3.6725 AED to the US dollar"])
    XCTAssertEqual(page.pegs.map { $0.page?.absoluteString }, [nil, "https://www.centralbank.ae/"], "only a web address is a link")
  }

  func testNoTableNoSources() {
    XCTAssertTrue(CurrencyAcknowledgements(nil).isEmpty, "before the first fetch Dew converts with none, and names none")
    let ecbOnly = CurrencyRates(source: "ecb", sourceName: "European Central Bank", date: "2026-11-12", base: "EUR",
                                rates: ["USD": 1.08], fetchedAt: 0)
    XCTAssertEqual(CurrencyAcknowledgements(ecbOnly).sources.map(\.id), ["ecb"], "an app's table from before the other sources")
    XCTAssertEqual(CurrencyAcknowledgements(ecbOnly).pegs, [])
  }

  func testTheCurrencyFilter() {
    let page = CurrencyAcknowledgements(rates)
    XCTAssertEqual(page.filtered("kazakhstan").sources.map(\.id), ["nbk"])
    XCTAssertEqual(page.filtered("twd").sources.map(\.id), ["hmrc"], "by currency")
    XCTAssertEqual(page.filtered("currency").sources.count, 3, "the section's own name keeps it all")
    XCTAssertEqual(page.filtered("peg").pegs.count, 2)
    XCTAssertEqual(page.filtered("open government licence").sources.map(\.id), ["hmrc"], "the statement under a closed row")
    XCTAssertEqual(page.filtered("information purposes").sources.map(\.id), ["ecb"], "and its terms' lines")
    XCTAssertTrue(page.filtered("sparkle").isEmpty)
  }
}
