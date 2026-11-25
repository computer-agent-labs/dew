import XCTest
@testable import DewCore

/// Currency conversions among Lazy Search's answers, from a fixed table, and the Mac's copy of the table
/// (`CurrencyRatesStore`): fetched at most once a day, kept offline.
@MainActor
final class LazySearchCurrencyTests: XCTestCase {
  private let rates = CurrencyRates(source: "ecb", sourceName: "European Central Bank", date: "2026-11-12", base: "EUR",
                                    rates: ["USD": 1.08, "JPY": 165, "GBP": 0.84, "CAD": 1.5, "INR": 90, "SEK": 11.45,
                                            "NOK": 11.7, "DKK": 7.46, "CNY": 7.7, "MXN": 21.7, "CHF": 0.94, "ISK": 149,
                                            "TRY": 37.2, "IDR": 17_124],
                                    fetchedAt: 0)
  /// 12 November 2026, 18:00 UTC.
  private let now = Date(timeIntervalSince1970: 1_794_506_400)

  private func answer(_ text: String, _ locale: String = "en_US", rates: CurrencyRates? = nil, now: Date? = nil)
    -> LazySearchLocalAnswer? {
    LazySearchLocalAnswer.answer(for: text, now: now ?? self.now, timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: locale),
                                 rates: rates ?? self.rates).map {
      var answer = $0
      answer.value = answer.value.replacingOccurrences(of: "\u{A0}", with: " ")
      return answer
    }
  }

  func testAnAmountInAnotherCurrency() throws {
    let usd = try XCTUnwrap(answer("5 usd in eur"))
    XCTAssertEqual(usd.kind, .currency)
    XCTAssertEqual(usd.value, "€4.63", "5 / 1.08")
    XCTAssertEqual(usd.question, "5 USD", "only what was asked: the day's rates need no date")
    XCTAssertEqual(usd.copyText, "4.63", "the number, without the symbol")
    XCTAssertEqual(usd.symbol, "dollarsign.arrow.circlepath")
    XCTAssertEqual(usd.note, "Converted with rates from the European Central Bank, November 12, 2026", "the source cited, by the row's ⓘ")
    XCTAssertEqual(usd.spoken, "€4.63, 5 USD. Converted with rates from the European Central Bank, November 12, 2026.")
    XCTAssertEqual(answer("€20 to yen")?.value, "¥3,300", "no fraction digits for yen")
    XCTAssertEqual(answer("€20 to yen")?.copyText, "3300")
    XCTAssertEqual(answer("how much is 20 pounds in usd?")?.value, "$25.71", "through the euro: 20 / 0.84 × 1.08")
    XCTAssertEqual(answer("convert $1,500 to cad")?.value, "CA$2,083.33")
    XCTAssertEqual(answer("100 swedish kronor as nok")?.value, "NOK 102.18")
    XCTAssertEqual(answer("20usd in eur")?.value, "€18.52")
  }

  func testNumbersAsTheMacsRegionWritesThem() {
    XCTAssertEqual(answer("1.500,50 eur in usd", "de_DE")?.value, "1.620,54 $")
    XCTAssertEqual(answer("1.500,50 eur in usd", "de_DE")?.copyText, "1620,54")
    XCTAssertNil(answer("1,5 eur in usd", "en_US"), "neither mark here")
  }

  func testANameThatCouldBeMoreThanOneCurrencyIsReadThroughTheRegion() {
    XCTAssertEqual(answer("20 eur in dollars")?.value, "$21.60", "a US Mac: US dollars")
    XCTAssertEqual(answer("20 eur in dollars", "en_CA")?.value, "$30.00", "a Canadian Mac: Canadian dollars")
    XCTAssertNil(answer("20 eur in dollars", "zh_TW"), "a Taiwanese Mac means TWD, which the table lacks")
    XCTAssertNil(answer("100 kr in eur"), "kr is four currencies: none on a US Mac")
    XCTAssertEqual(answer("100 kr in eur", "sv_SE")?.value, "8,73 €", "a Swedish Mac: kronor")
    XCTAssertNil(answer("1000 rupees in usd", "en_PK"), "a Pakistani Mac means PKR")
    XCTAssertEqual(answer("1000 rupees in usd")?.value, "$12.00")
    XCTAssertEqual(answer("¥1000 in usd", "zh_CN")?.value, "US$140.26", "a Chinese Mac's ¥ is yuan")
  }

  func testDollarSignIsTheRegionsPeso() {
    XCTAssertEqual(answer("$100 in usd", "es_MX")?.value, "USD 4.98", "a Mexican Mac's $ is pesos: 100 / 21.7 × 1.08")
    XCTAssertNil(answer("$100 in usd", "es_AR"), "an Argentinian Mac's $ is ARS, which the table lacks")
    XCTAssertNil(answer("$100 in eur", "es_CL"))
    XCTAssertEqual(answer("100 dollars in eur", "es_MX")?.value, "EUR 92.59", "\"dollars\" stays US dollars")
    XCTAssertEqual(answer("$100 in eur")?.value, "€92.59", "a US Mac: US dollars")
  }

  func testFrancKronaAndLiraAreReadThroughTheRegion() {
    XCTAssertEqual(answer("10 francs in eur")?.value, "€10.64", "Swiss francs elsewhere")
    XCTAssertNil(answer("1000 francs in eur", "fr_SN"), "a Senegalese Mac means the CFA franc")
    XCTAssertEqual(answer("10 swiss francs in eur", "fr_SN")?.value, "10,64 €", "named: Swiss")
    XCTAssertEqual(answer("100 krona in eur")?.value, "€8.73", "Swedish elsewhere")
    XCTAssertEqual(answer("100 krona in eur", "is_IS")?.value, "0,67 EUR", "an Icelandic Mac means its króna")
    XCTAssertEqual(answer("100 lira in eur")?.value, "€2.69", "Turkish elsewhere")
    XCTAssertNil(answer("100 lira in eur", "ar_LB"), "a Lebanese Mac means its pound, called lira")
  }

  func testNoAnswerForAmountsTooBigOrTooSmallToShow() {
    XCTAssertNil(answer("1e16 usd in eur"))
    XCTAssertNil(answer("1000000000000000 usd in eur"), "at 1e15 and above, digits a Double doesn't hold")
    XCTAssertNil(answer("1 idr in jpy"), "rounds to ¥0: no answer, rather than \"worthless\"")
    XCTAssertEqual(answer("1000 idr in jpy")?.value, "¥10")
    XCTAssertEqual(answer("1 usd in eur")?.value, "€0.93")
  }

  func testRoundingIsHalfUp() {
    let even = CurrencyRates(source: "ecb", sourceName: "European Central Bank", date: "2026-11-12", base: "EUR",
                             rates: ["USD": 1, "GBP": 0.5], fetchedAt: 0)
    XCTAssertEqual(answer("0.25 usd in gbp", rates: even)?.value, "£0.13", "0.125 rounds up, not to the even 0.12")
    XCTAssertEqual(answer("0.25 usd in gbp", rates: even)?.copyText, "0.13")
  }

  func testTheServersWordsAreLiteralInTheCredit() throws {
    let name = "Bank [of](https://example.com) *the* `Test` <b> HTTPS://x.example www.y.example z@q.example "
      + "https://bücher.example/ü # 1. \\ end"
    let odd = CurrencyRates(source: "ecb", sourceName: name, date: "2026-11-12",
                            base: "EUR", rates: ["USD": 1.0832], fetchedAt: 0)
    let shown = try XCTUnwrap(answer("20 usd in eur", rates: odd))
    XCTAssertEqual(shown.credit, "Converted with rates from the \(name), November 12, 2026", "the words as they are: no escapes")
    XCTAssertEqual(shown.creditLinks, [])
    let text = LazySearchLocalAnswer.creditText(shown.credit ?? "", links: shown.creditLinks)
    XCTAssertEqual(String(text.characters), shown.credit)
    XCTAssertFalse(text.runs.contains { $0.link != nil || $0.inlinePresentationIntent != nil }, "no link, emphasis or code")
    let licence = LazySearchLocalAnswer.CreditLink(words: "the licence", url: URL(string: "https://example.com/l")!)
    let linked = LazySearchLocalAnswer.creditText("The licence's words: see the licence.", links: [licence])
    XCTAssertEqual(linked.runs.compactMap { $0.link == nil ? nil : String(linked[$0.range].characters) }, ["the licence"],
                   "the app's link on its own words, the last place they appear")
  }

  func testNoAnswerWithoutTheRatesOrForACurrencyTheyLack() {
    XCTAssertNil(LazySearchLocalAnswer.answer(for: "5 usd in eur", now: now, locale: Locale(identifier: "en_US")), "no table yet")
    XCTAssertNil(answer("5 usd in rub"), "not in the ECB's table")
    XCTAssertNil(answer("5 usd in usd"))
    XCTAssertNil(answer("5 dollars in usd"), "the same currency")
    XCTAssertNil(answer("usd in eur"), "no amount")
    XCTAssertNil(answer("5 in eur"), "no currency")
    XCTAssertNil(answer("5 usd 6 in eur"))
    XCTAssertNil(answer("5 widgets in eur"))
    XCTAssertEqual(answer("5 km in miles")?.kind, .unit, "units are still units")
    XCTAssertEqual(answer("5 + 3")?.kind, .sum)
  }

  func testRatesMoreThanThreeDaysOldSayTheirDay() {
    let day: TimeInterval = 86_400
    // The rates are for 12 November; `now` is that day at 18:00 UTC.
    XCTAssertEqual(answer("5 usd in eur", now: now.addingTimeInterval(3 * day))?.question, "5 USD",
                   "3 days on (Friday's rates on Monday): no date")
    XCTAssertEqual(answer("5 usd in eur", now: now.addingTimeInterval(4 * day))?.question, "5 USD · rates from Nov 12")
    XCTAssertEqual(answer("5 usd in eur", now: now.addingTimeInterval(4 * day))?.spoken,
                   "€4.63, 5 USD · rates from Nov 12. Converted with rates from the European Central Bank, November 12, 2026.")
  }

  func testRatesFromAnotherYearSayTheYearAndAMonthOldOnesAnswerNothing() {
    let old = CurrencyRates(source: "ecb", sourceName: "European Central Bank", date: "2025-12-30", base: "EUR",
                            rates: rates.rates, fetchedAt: 0)
    let january = Date(timeIntervalSince1970: 1_767_614_400)   // 5 January 2026, 12:00 UTC
    XCTAssertEqual(answer("5 usd in eur", rates: old, now: january)?.question, "5 USD · rates from Dec 30, 2025",
                   "kept offline over the new year: the date says how old")
    XCTAssertNil(answer("5 usd in eur", rates: old, now: january.addingTimeInterval(30 * 86_400)), "a month old: no answer")
  }

  func testTheBarListsAConversionFirstWithTheRatesInItsSpokenText() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    // The table's day, not today's: rates 30 days old answer nothing, so a real clock would fail this from December.
    env.now = { [now] in now }
    var snapshot = LazySearchSnapshot.capture(env)
    snapshot.currencyRates = rates
    env.modals.present(.lazySearch(LazySearchRequest()))
    let model = LazySearchModel(env: env, snapshot: snapshot)
    model.searchText = "5 usd in eur"
    let row = model.flatOptions.first { $0.style == .answer }
    XCTAssertEqual(row?.style, .answer)
    XCTAssertEqual(row?.subtitle, "5 USD", "the row keeps to the question")
    XCTAssertEqual(row?.credit, "Converted with rates from the European Central Bank, November 12, 2026", "cited by the ⓘ: no link, none asked for")
    // The ⓘ opens it, and closes it; a new text closes it. Nothing is chosen.
    let opened = try XCTUnwrap(row)
    model.toggleCredit(opened)
    XCTAssertEqual(model.openCredit, opened.id)
    XCTAssertNotNil(env.modals.modal, "the bar stays open")
    model.toggleCredit(opened)
    XCTAssertNil(model.openCredit)
    model.toggleCredit(opened)
    model.searchText = "5 usd in jpy"
    XCTAssertNil(model.openCredit, "a new text closes it")
    XCTAssertEqual(row?.spoken?.contains("European Central Bank"), true, "and to VoiceOver")
  }

  // MARK: The Mac's copy

  private func store(_ transport: FakeDewTransport, _ defaults: UserDefaults, now: @escaping () -> Date,
                     firstLook: TimeInterval = 30, check: TimeInterval = 3600) -> CurrencyRatesStore {
    let api = DewAPIClient(config: DewTestConfig.config, transport: transport)
    return CurrencyRatesStore(api: api, defaults: defaults, now: now, firstLook: firstLook, check: check)
  }

  func testStartLooksAfterLaunchThenEveryCheckAndStopsOnStop() async throws {
    let defaults = UserDefaults(suiteName: "CurrencyRates-\(UUID().uuidString)")!
    let transport = FakeDewTransport()
    transport.set("GET", "/v1/rates", ratesJSON("2026-11-12"))
    var clock = now
    let rates = store(transport, defaults, now: { clock }, firstLook: 0.05, check: 0.05)
    rates.start()
    for _ in 0..<200 where rates.rates == nil { try await Task.sleep(nanoseconds: 10_000_000) }
    XCTAssertEqual(rates.rates?.date, "2026-11-12", "the first look, a little after start")
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(transport.requests("GET", "/v1/rates").count, 1, "looks again every check, but fetches once a day")
    clock = now.addingTimeInterval(25 * 3600)
    transport.set("GET", "/v1/rates", ratesJSON("2026-11-13"))
    for _ in 0..<200 where rates.rates?.date != "2026-11-13" { try await Task.sleep(nanoseconds: 10_000_000) }
    XCTAssertEqual(rates.rates?.date, "2026-11-13", "a day on: the next look fetches")
    rates.stop()
    let fetched = transport.requests("GET", "/v1/rates").count
    clock = now.addingTimeInterval(50 * 3600)
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(transport.requests("GET", "/v1/rates").count, fetched, "stopped: no more looks")
  }

  private func ratesJSON(_ date: String) -> FakeDewTransport.Response {
    .json(["source": "ecb", "sourceName": "European Central Bank", "sourceURL": "https://www.ecb.europa.eu/", "date": date,
           "base": "EUR", "rates": ["USD": 1.08, "JPY": 165], "fetchedAt": 1_794_506_400_000])
  }

  func testTheTableIsFetchedAtMostOnceADayAndKeptOffline() async {
    let defaults = UserDefaults(suiteName: "CurrencyRates-\(UUID().uuidString)")!
    let transport = FakeDewTransport()
    transport.set("GET", "/v1/rates", ratesJSON("2026-11-12"))
    var clock = now
    let first = store(transport, defaults) { clock }
    let fetched = await first.refreshIfDue()
    XCTAssertTrue(fetched)
    XCTAssertEqual(first.rates?.date, "2026-11-12")
    XCTAssertNil(transport.requests("GET", "/v1/rates").first?.value(forHTTPHeaderField: "Authorization"), "no sign-in sent")
    clock = now.addingTimeInterval(23 * 3600)
    let again = await first.refreshIfDue()
    XCTAssertFalse(again, "not a day yet")
    XCTAssertEqual(transport.requests("GET", "/v1/rates").count, 1)

    // Next launch, offline: the kept table answers.
    transport.offline = true
    let relaunched = store(transport, defaults) { clock }
    XCTAssertEqual(relaunched.rates?.date, "2026-11-12", "read from the Mac")
    clock = now.addingTimeInterval(25 * 3600)
    let offline = await relaunched.refreshIfDue()
    XCTAssertFalse(offline, "a failed fetch keeps the last table")
    XCTAssertEqual(relaunched.rates?.date, "2026-11-12")
    transport.offline = false
    transport.set("GET", "/v1/rates", ratesJSON("2026-11-13"))
    let next = await relaunched.refreshIfDue()
    XCTAssertTrue(next, "due again once it has failed")
    XCTAssertEqual(relaunched.rates?.date, "2026-11-13")
  }
}
