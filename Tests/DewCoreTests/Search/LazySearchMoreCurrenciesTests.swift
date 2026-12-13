import XCTest
@testable import DewCore

/// The currencies beyond the ECB's: official pegs, the National Bank of Kazakhstan and HMRC's month, each currency's
/// source named in the tooltip and to VoiceOver, the ECB whenever its rates are used, and HMRC's conversions within its
/// own month.
final class LazySearchMoreCurrenciesTests: XCTestCase {
  private static let gbpPerEur = 1.18, usdPerGbp = 1.30
  /// The server's table (`GET /v1/rates`) for 12 November 2026, cut to the currencies used here. HMRC's month: units per
  /// pound on 1 November.
  private let rates = CurrencyRates(
    source: "ecb", sourceName: "European Central Bank", date: "2026-11-12", base: "EUR",
    rates: ["USD": 1.0832, "GBP": 0.84115, "JPY": 165.42],
    fetchedAt: 0,
    extraRates: ["AED": 3.6725 * 1.0832, "XOF": 655.957, "SAR": 3.75 * 1.0832, "KZT": 585.1, "TWD": 41.6 / gbpPerEur,
                 "ARS": 1950 / gbpPerEur, "MAD": 12.9 / gbpPerEur, "KWD": 0.40 / gbpPerEur, "PKR": 362 / gbpPerEur],
    currencySources: ["AED": "peg:AED", "XOF": "peg:XOF", "SAR": "peg:SAR", "KZT": "nbk", "TWD": "hmrc", "ARS": "hmrc",
                      "MAD": "hmrc", "KWD": "hmrc", "PKR": "hmrc"],
    sources: [
      "peg:AED": .init(name: "the Central Bank of the UAE's peg of 3.6725 AED to the US dollar", date: "2026-11-12", cadence: "fixed", viaEcb: true),
      "peg:SAR": .init(name: "the Saudi Central Bank's peg of 3.75 SAR to the US dollar", date: "2026-11-12", cadence: "fixed", viaEcb: true),
      "peg:XOF": .init(name: "the BCEAO's peg of 655.957 XOF to the euro", date: "2026-11-12", cadence: "fixed", viaEcb: false),
      "nbk": .init(name: "the National Bank of Kazakhstan", date: "2026-11-12", cadence: "daily", viaEcb: true),
      "hmrc": .init(name: "HMRC's monthly exchange rates", date: "2026-11-01", cadence: "monthly", viaEcb: false,
                    notice: "Contains public sector information licensed under the Open Government Licence v3.0.",
                    licenseURL: "https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/"),
    ],
    sourceTables: [
      "nbk": .init(base: "USD", date: "2026-11-12", rates: ["KZT": 540.2]),
      "hmrc": .init(base: "GBP", date: "2026-11-01", rates: ["EUR": gbpPerEur, "USD": usdPerGbp, "JPY": 196.0, "TWD": 41.6,
                                                             "ARS": 1950, "MAD": 12.9, "KWD": 0.40, "PKR": 362]),
    ])
  /// 12 November 2026, 18:00 UTC.
  private let now = Date(timeIntervalSince1970: 1_794_506_400)
  private let hmrc = "HMRC's monthly exchange rates, November 1, 2026"
  /// OGL v3.0's statement, after the sources (HMRC gives none of its own).
  private let ogl = ". Contains public sector information licensed under the Open Government Licence v3.0"

  private func answer(_ text: String, _ locale: String = "en_US", now: Date? = nil, rates: CurrencyRates? = nil) -> LazySearchLocalAnswer? {
    LazySearchLocalAnswer.answer(for: text, now: now ?? self.now, timeZone: TimeZone(identifier: "UTC")!,
                                 locale: Locale(identifier: locale), rates: rates ?? self.rates).map {
      var answer = $0
      answer.value = answer.value.replacingOccurrences(of: "\u{A0}", with: " ")
      return answer
    }
  }

  /// The credit's links as the ⓘ shows them: each one's words and address.
  func shownLinks(_ answer: LazySearchLocalAnswer?) -> [String] {
    let text = LazySearchLocalAnswer.creditText(answer?.credit ?? "", links: answer?.creditLinks ?? [])
    return text.runs.compactMap { run in run.link.map { "\(String(text[run.range].characters)) → \($0.absoluteString)" } }
  }

  func testTheServersWordsAreLiteralAndOnlyAWebLicenseIsLinked() throws {
    var odd = rates
    odd.sources?["hmrc"]?.name = "HMRC's [rates](https://example.com) at www.example.com and https://bücher.example/ü"
    odd.sources?["hmrc"]?.notice = "Contains *public* information licensed under the Open Government Licence v3.0."
    let shown = answer("1000 twd in usd", rates: odd)
    XCTAssertEqual(shown?.credit, "Converted with rates from HMRC's [rates](https://example.com) at www.example.com and "
                   + "https://bücher.example/ü, November 1, 2026. Contains *public* information licensed under the Open "
                   + "Government Licence v3.0", "the words as they are")  // lint: spelling-ok the licence's own name
    XCTAssertEqual(shownLinks(shown), ["Open Government Licence v3.0 → https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/"], "only the license is a link")
    odd.sources?["hmrc"]?.licenseURL = "javascript:alert(1)"
    XCTAssertEqual(shownLinks(answer("1000 twd in usd", rates: odd)), [], "a web address only")
  }

  func testAPegToTheDollarCitesItsPegAndTheECB() throws {
    let aed = try XCTUnwrap(answer("100 usd in aed"))
    XCTAssertEqual(aed.value, "AED 367.25", "the peg exactly: 100 × 3.6725")
    XCTAssertEqual(aed.question, "100 USD")
    XCTAssertEqual(aed.note, "Converted with rates from the European Central Bank, November 12, 2026, and the Central Bank of the UAE's "
                   + "peg of 3.6725 AED to the US dollar")
  }

  func testAPegToTheEuroWithTheEuroCitesOnlyItsPeg() {
    XCTAssertEqual(answer("1000 cfa francs in eur")?.value, "€1.52", "655.957 to the euro")
    XCTAssertEqual(answer("1000 cfa francs in eur")?.note, "Converted with rates from the BCEAO's peg of 655.957 XOF to the euro",
                   "no ECB rate in it, so no ECB credit")
    XCTAssertEqual(answer("1000 francs in eur", "fr_SN")?.value, "1,52 €", "a Senegalese Mac's francs are CFA francs")
  }

  func testHMRCsCurrenciesConvertWithinItsOwnMonth() throws {
    let twd = try XCTUnwrap(answer("1000 twd in usd"))
    XCTAssertEqual(twd.value, "$31.25", "HMRC's own dollar: 1000 / 41.6 × 1.30, not today's ECB rate")
    XCTAssertEqual(twd.question, "1,000 TWD · rates from Nov 1", "a month's rates, 11 days on: it says so")
    XCTAssertEqual(twd.note, "Converted with rates from \(hmrc)\(ogl)", "all of it HMRC's month: no ECB credit; OGL's statement")
    XCTAssertEqual(twd.spoken, "$31.25, 1,000 TWD · rates from Nov 1. Converted with rates from \(hmrc)\(ogl).")
    XCTAssertEqual(twd.credit, "Converted with rates from \(hmrc)\(ogl)", "the ⓘ's credit: the note's words")
    XCTAssertEqual(shownLinks(twd), ["Open Government Licence v3.0 → https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/"],
                   "the license linked on its name, as OGL asks: a link whose words are its address would read as the address")
    XCTAssertEqual(answer("10000 kzt in usd")?.credit, "Converted with rates from the National Bank of Kazakhstan, November 12, 2026")
    XCTAssertEqual(shownLinks(answer("10000 kzt in usd")), [], "no link where none is asked for")
    XCTAssertEqual(answer("1000 twd in eur")?.note, "Converted with rates from \(hmrc)\(ogl)", "HMRC's own euro too")
    XCTAssertEqual(answer("1000 twd in jpy")?.value, "¥4,712", "and its yen: 1000 / 41.6 × 196")
  }

  func testAConversionThroughTheECBCreditsIt() throws {
    let kzt = try XCTUnwrap(answer("10000 tenge in twd"))
    XCTAssertEqual(kzt.note, "Converted with rates from the National Bank of Kazakhstan, November 12, 2026, and \(hmrc), and the European "
                   + "Central Bank, November 12, 2026\(ogl)", "tenge per dollar goes through the ECB's dollar")
    XCTAssertEqual(kzt.question, "10,000 KZT · rates from Nov 1", "the oldest source's day")
    XCTAssertEqual(answer("10000 kzt in usd")?.note, "Converted with rates from the National Bank of Kazakhstan, November 12, 2026",
                   "within Kazakhstan's own day: tenge per dollar, no OGL statement")
  }

  func testAMonthsRatesStayGoodFortyDays() {
    let day: TimeInterval = 86_400
    XCTAssertNotNil(answer("1000 twd in usd", now: now.addingTimeInterval(25 * day)), "7 December: 36 days after the 1st")
    XCTAssertNil(answer("1000 twd in usd", now: now.addingTimeInterval(30 * day)), "12 December: 41 days")
    XCTAssertNil(answer("100 usd in jpy", now: now.addingTimeInterval(30 * day)), "a day's rates a month on: none")
  }

  func testNamesThatAreSeveralCurrenciesAreReadThroughTheRegion() {
    XCTAssertNil(answer("10 dinars in usd"), "dinars are eight currencies: none on a US Mac")
    XCTAssertEqual(answer("10 dinars in usd", "en_KW")?.value, "US$32.50", "a Kuwaiti Mac's dinars are KWD")
    XCTAssertNil(answer("100 dirhams in usd"), "the UAE's or Morocco's: none on a US Mac")
    XCTAssertEqual(answer("100 dirhams in usd", "en_AE")?.value, "$27.23", "an Emirati Mac's dirhams are AED")
    XCTAssertEqual(answer("100 dirhams in usd", "fr_MA")?.value, "10,08 $US", "a Moroccan Mac's are MAD")
    XCTAssertNil(answer("100 riyals in usd"), "Saudi, Qatari, Omani, Yemeni, Iranian: none on a US Mac")
    // The amount, not en_SA's punctuation, which differs by macOS: "$26.67" here, "\u{200E}$ 26.67" on a test Mac.
    XCTAssertEqual(answer("100 riyals in usd", "en_SA")?.value.filter { $0.isNumber || $0 == "." }, "26.67",
                   "a Saudi Mac's riyals are SAR")
    XCTAssertEqual(answer("1000 rupees in usd", "en_PK")?.value, "US$3.59", "a Pakistani Mac's rupees are PKR")
    XCTAssertEqual(answer("1000 nt$ in usd")?.value, "$31.25")
    XCTAssertEqual(answer("$10000 in usd", "es_AR")?.question.hasPrefix("10.000 ARS · rates from "), true, "an Argentinian Mac's $")
    XCTAssertNil(answer("100 rub in usd"), "no RUB, from any source")
  }
}
