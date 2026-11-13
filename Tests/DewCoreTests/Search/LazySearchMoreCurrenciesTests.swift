import XCTest
@testable import DewCore

/// The currencies beyond the ECB's: official pegs, Norges
/// Bank, the National Bank of Kazakhstan and HMRC's month, each currency's source named in the tooltip and to VoiceOver.
final class LazySearchMoreCurrenciesTests: XCTestCase {
  /// The server's table (`GET /v1/rates`) for 12 November 2026, cut to the currencies used here.
  private let rates = CurrencyRates(
    source: "ecb", sourceName: "European Central Bank", date: "2026-11-12", base: "EUR",
    rates: ["USD": 1.0832, "GBP": 0.84115, "NOK": 11.7065, "AED": 3.6725 * 1.0832, "XOF": 655.957, "TWD": 34.4,
            "KZT": 540.2, "ARS": 1598.3, "MAD": 10.9, "KWD": 0.333, "PKR": 301.5, "NGN": 1650],
    fetchedAt: 0,
    currencySources: ["AED": "peg:AED", "XOF": "peg:XOF", "TWD": "norges", "PKR": "norges", "KZT": "nbk", "ARS": "hmrc",
                      "MAD": "hmrc", "KWD": "hmrc", "NGN": "hmrc"],
    sources: [
      "ecb": .init(name: "European Central Bank", date: "2026-11-12"),
      "peg:AED": .init(name: "the Central Bank of the UAE's peg of 3.6725 AED to the US dollar", date: "2026-11-12"),
      "peg:XOF": .init(name: "the BCEAO's peg of 655.957 XOF to the euro", date: "2026-11-12"),
      "norges": .init(name: "Norges Bank", date: "2026-11-12"),
      "nbk": .init(name: "the National Bank of Kazakhstan", date: "2026-11-12"),
      "hmrc": .init(name: "HMRC's monthly rates (Open Government Licence v3.0)", date: "2026-11-01"),
    ])
  /// 12 November 2026, 18:00 UTC.
  private let now = Date(timeIntervalSince1970: 1_794_506_400)

  private func answer(_ text: String, _ locale: String = "en_US") -> LazySearchLocalAnswer? {
    LazySearchLocalAnswer.answer(for: text, now: now, timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: locale),
                                 rates: rates).map {
      var answer = $0
      answer.value = answer.value.replacingOccurrences(of: "\u{A0}", with: " ")
      return answer
    }
  }

  func testAPeggedCurrencyCitesItsPegAndTheECB() throws {
    let aed = try XCTUnwrap(answer("100 usd in aed"))
    XCTAssertEqual(aed.value, "AED 367.25", "the peg exactly: 100 × 3.6725")
    XCTAssertEqual(aed.question, "100 USD")
    XCTAssertEqual(aed.note, "Rates from the European Central Bank, November 12, 2026, and the Central Bank of the UAE's "
                   + "peg of 3.6725 AED to the US dollar")
    XCTAssertEqual(answer("100 dirhams in usd")?.value, "$27.23", "dirhams are the UAE's elsewhere")
    XCTAssertEqual(answer("1000 cfa francs in eur")?.value, "€1.52", "655.957 to the euro")
    XCTAssertEqual(answer("1000 francs in eur", "fr_SN")?.value, "1,52 €", "a Senegalese Mac's francs are CFA francs now")
  }

  func testACentralBanksCurrencyCitesItsBankAndDay() throws {
    let twd = try XCTUnwrap(answer("1000 twd in usd"))
    XCTAssertEqual(twd.value, "$31.49", "1000 / 34.4 × 1.0832")
    XCTAssertEqual(twd.question, "1,000 TWD", "Norges Bank's day: no date")
    XCTAssertEqual(twd.note, "Rates from Norges Bank, November 12, 2026, and the European Central Bank, November 12, 2026")
    XCTAssertEqual(answer("1000 nt$ in usd")?.value, "$31.49")
    XCTAssertEqual(answer("$1000 in usd", "zh_TW")?.value, "US$31.49", "a Taiwanese Mac's $ is TWD")
    XCTAssertEqual(answer("10000 tenge in usd")?.note?.contains("the National Bank of Kazakhstan, November 12, 2026"), true)
  }

  func testAMonthlyRateSaysItsDayOnTheRow() throws {
    let ars = try XCTUnwrap(answer("10000 ars in usd"))
    XCTAssertEqual(ars.question, "10,000 ARS · rates from Nov 1", "HMRC's month is 11 days old: it says so")
    XCTAssertEqual(ars.note?.hasPrefix("Rates from HMRC's monthly rates (Open Government Licence v3.0), November 1, 2026"), true)
    XCTAssertEqual(answer("$10000 in usd", "es_AR")?.question.hasPrefix("10.000 ARS · rates from "), true,
                   "an Argentinian Mac's $ is ARS now")
  }

  func testNamesThatAreSeveralCurrenciesAreReadThroughTheRegion() {
    XCTAssertNil(answer("10 dinars in usd"), "dinars are eight currencies: none on a US Mac")
    XCTAssertEqual(answer("10 dinars in usd", "en_KW")?.value, "US$32.53", "a Kuwaiti Mac's dinars are KWD")
    XCTAssertEqual(answer("100 dirhams in usd", "fr_MA")?.value, "9,94 $US", "a Moroccan Mac's dirhams are MAD")
    XCTAssertEqual(answer("1000 rupees in usd", "en_PK")?.value, "US$3.59", "a Pakistani Mac's rupees are PKR now")
    XCTAssertNil(answer("100 shillings in usd"), "Kenyan, Tanzanian, Ugandan, Somali: none on a US Mac, KES not even in this table")
    XCTAssertNil(answer("100 rub in usd"), "no RUB, from any source")
  }
}
