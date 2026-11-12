import Foundation

/// Currency conversions among Lazy Search's answers on the Mac: "5 usd in
/// eur", "€20 to yen", "20 euros in dollars", from the day's table Dew keeps on the Mac (`CurrencyRates`). Nothing typed
/// leaves the Mac. As with every answer, a wrong one is worse than none: a name that could be more than one currency
/// ("kr", or "dollars" on a Mac set to a region with its own dollar) and a currency the table lacks get no answer.
extension LazySearchLocalAnswer {
  /// A currency's names and symbols as people type them: `main` is what it means, unless the Mac's region uses one of
  /// `also` (a Canadian's "$" is CAD) or `conflicts` (a Taiwanese "$" is TWD, which the table lacks: no answer). No
  /// `main`: it needs the region to say which.
  struct CurrencyName {
    var main: String?
    var also: [String] = []
    var conflicts: [String] = []
  }

  static let otherDollars = ["TWD", "JMD", "TTD", "BSD", "BBD", "BZD", "FJD", "LRD", "NAD", "SRD", "GYD", "KYD", "XCD", "BMD", "SBD"]
  static let otherPesos = ["ARS", "CLP", "COP", "CUP", "DOP", "UYU"]
  static let dollar = CurrencyName(main: "USD", also: ["CAD", "AUD", "NZD", "SGD", "HKD"], conflicts: otherDollars)
  /// "$" is also the peso's sign: Mexico's (in the table) and Argentina's, Chile's… (not; about 1000× off in Argentina).
  static let dollarSign = CurrencyName(main: "USD", also: dollar.also + ["MXN"], conflicts: otherDollars + otherPesos)
  static let pound = CurrencyName(main: "GBP", conflicts: ["EGP", "LBP", "SYP", "SDG", "SSP", "GIP", "FKP"])
  static let rupee = CurrencyName(main: "INR", conflicts: ["PKR", "LKR", "NPR", "MUR", "SCR"])
  static let peso = CurrencyName(main: "MXN", also: ["PHP"], conflicts: otherPesos)
  static let krone = CurrencyName(also: ["NOK", "DKK"])

  static let currencyNames: [String: CurrencyName] = {
    var names: [String: CurrencyName] = [:]
    func add(_ name: CurrencyName, _ words: [String]) { for word in words { names[word] = name } }
    func add(_ code: String, _ words: [String]) { add(CurrencyName(main: code), words) }
    add(dollarSign, ["$"])
    add(dollar, ["dollar", "dollars", "buck", "bucks"])
    add("USD", ["us$", "us dollar", "us dollars", "american dollar", "american dollars"])
    add("CAD", ["c$", "ca$", "cad$", "canadian dollar", "canadian dollars"])
    add("AUD", ["a$", "au$", "australian dollar", "australian dollars", "aussie dollar", "aussie dollars"])
    add("NZD", ["nz$", "new zealand dollar", "new zealand dollars"])
    add("SGD", ["s$", "singapore dollar", "singapore dollars"])
    add("HKD", ["hk$", "hong kong dollar", "hong kong dollars"])
    add("EUR", ["€", "euro", "euros"])
    add(pound, ["£", "pound", "pounds", "quid"])
    add("GBP", ["sterling", "pound sterling", "pounds sterling", "british pound", "british pounds"])
    add(CurrencyName(main: "JPY", also: ["CNY"]), ["¥"])
    add("JPY", ["yen", "japanese yen"])
    add("CNY", ["yuan", "renminbi", "rmb", "chinese yuan"])
    add(rupee, ["₹", "rupee", "rupees", "rs"])
    add("INR", ["indian rupee", "indian rupees"])
    add(CurrencyName(main: "KRW", conflicts: ["KPW"]), ["₩", "won"])
    add("KRW", ["korean won", "south korean won"])
    // The CFA, CFP, Congolese, Guinean, Rwandan, Burundian, Djiboutian and Comorian francs aren't in the table.
    add(CurrencyName(main: "CHF", conflicts: ["XOF", "XAF", "XPF", "CDF", "GNF", "RWF", "BIF", "DJF", "KMF"]), ["franc", "francs"])
    add("CHF", ["swiss franc", "swiss francs"])
    add("BRL", ["r$", "real", "reais", "brazilian real", "brazilian reais"])
    add(peso, ["peso", "pesos"])
    add("MXN", ["mexican peso", "mexican pesos"])
    add("PHP", ["₱", "philippine peso", "philippine pesos"])
    add(CurrencyName(also: ["SEK", "NOK", "DKK", "ISK"]), ["kr"])
    add(CurrencyName(main: "SEK", also: ["ISK"]), ["krona"])
    add("SEK", ["kronor", "swedish krona", "swedish kronor"])
    add(krone, ["krone", "kroner"])
    add("NOK", ["norwegian krone", "norwegian kroner"])
    add("DKK", ["danish krone", "danish kroner"])
    add("PLN", ["zł", "zloty", "zlotys", "złoty", "polish zloty"])
    add(CurrencyName(main: "TRY", conflicts: ["LBP", "SYP"]), ["lira"])
    add("TRY", ["₺", "turkish lira"])
    add("ZAR", ["rand", "south african rand"])
    add("THB", ["฿", "baht", "thai baht"])
    add("MYR", ["ringgit", "malaysian ringgit"])
    add("IDR", ["rupiah", "indonesian rupiah"])
    add("ILS", ["₪", "shekel", "shekels", "nis", "israeli shekel", "israeli shekels"])
    add("HUF", ["forint", "forints", "hungarian forint"])
    add("CZK", ["kč", "koruna", "czech koruna"])
    add("RON", ["leu", "lei", "romanian leu"])
    return names
  }()

  /// The currency `name` means here, if the table has it: an ISO code the table has ("usd"), else a name or symbol, read
  /// through the Mac's region where it could be more than one.
  static func currencyCode(_ name: String, rates: CurrencyRates, locale: Locale) -> String? {
    let word = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let upper = word.uppercased()
    if upper.count == 3, upper.allSatisfy(\.isLetter), rates.rate(upper) != nil { return upper }
    guard let named = currencyNames[word] else { return nil }
    let region = locale.currency?.identifier
    let code: String?
    if let region, region == named.main || named.also.contains(region) {
      code = region
    } else if let region, named.conflicts.contains(region) {
      code = nil
    } else {
      code = named.main
    }
    return code.flatMap { rates.rate($0) != nil ? $0 : nil }
  }

  /// "5 usd in eur", "€20 to yen", "20 eur to $", "1,500 yen in usd" (numbers already in "." form,
  /// `normalizedNumbers`). The amount and its currency on the left, in either order; in, to, into or as; a currency on
  /// the right.
  static func currency(_ q: String, rates: CurrencyRates?, locale: Locale, now: Date) -> LazySearchLocalAnswer? {
    // Rates a month old (a Mac offline that long) answer nothing: the date on the row wouldn't make them right.
    guard let rates, let day = rates.day, now.timeIntervalSince(day) < maxAge,
          let match = currencyPattern.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)),
          let leftRange = Range(match.range(at: 1), in: q), let rightRange = Range(match.range(at: 2), in: q) else { return nil }
    let left = String(q[leftRange]), right = String(q[rightRange]).trimmingCharacters(in: .whitespaces)
    guard let number = amountPattern.firstMatch(in: left, range: NSRange(left.startIndex..., in: left)),
          let numberRange = Range(number.range, in: left), let amount = Double(left[numberRange]), amount < 1e15 else { return nil }
    let name = (String(left[..<numberRange.lowerBound]) + " " + String(left[numberRange.upperBound...]))
      .trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, !name.contains(where: \.isNumber), let from = currencyCode(name, rates: rates, locale: locale),
          let to = currencyCode(right, rates: rates, locale: locale), from != to,
          let converted = rates.convert(amount, from: from, to: to), converted.isFinite, converted < 1e15 else { return nil }

    let money = NumberFormatter()
    money.locale = locale
    money.numberStyle = .currency
    money.currencyCode = to
    money.roundingMode = .halfUp
    let digits = money.maximumFractionDigits
    // Nothing that rounds to zero ("1 idr in jpy" at no digits): "¥0" reads as worthless, not as small.
    let unit = pow(10, Double(digits))
    guard (converted * unit).rounded(.toNearestOrAwayFromZero) >= 1 else { return nil }
    let plain = NumberFormatter()
    plain.locale = locale
    plain.numberStyle = .decimal
    plain.usesGroupingSeparator = false
    plain.minimumFractionDigits = digits
    plain.maximumFractionDigits = digits
    plain.roundingMode = .halfUp
    let asked = NumberFormatter()
    asked.locale = locale
    asked.numberStyle = .decimal
    asked.maximumFractionDigits = 2
    asked.roundingMode = .halfUp
    guard let shown = money.string(from: NSNumber(value: converted)), let copy = plain.string(from: NSNumber(value: converted)),
          let amountShown = asked.string(from: NSNumber(value: amount)) else { return nil }

    // The row says only what was asked ("20 USD"); "rates from Nov 2" too when the rates are more than 3 days old (kept
    // offline), a weekend's Friday rates on Monday not counting; with the year when it isn't this one. The source and
    // its day are cited by the row's ⓘ and to VoiceOver (the ECB asks to be cited).
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
    let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
    let short = DateFormatter(), long = DateFormatter()
    for formatter in [short, long] {
      formatter.locale = locale
      formatter.timeZone = calendar.timeZone
    }
    short.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMy")
    long.setLocalizedDateFormatFromTemplate("dMMMMy")
    let typed = "\(amountShown) \(from)"
    let question = age > Self.staleAfterDays ? "\(typed) · rates from \(short.string(from: day))" : typed
    let note = "Rates from the \(rates.sourceName), \(long.string(from: day))"
    return LazySearchLocalAnswer(kind: .currency, value: shown, question: question, copyText: copy,
                                 spoken: "\(shown), \(question). \(note).", note: note)
  }

  /// Older rates answer nothing (30 days).
  static let maxAge: TimeInterval = 30 * 24 * 60 * 60
  /// Rates more days old than this say their day on the row.
  static let staleAfterDays = 3

  /// The amount and its currency, then in, to, into or as, then a currency.
  static let currencyPattern = try! NSRegularExpression(pattern: "^(.{1,30}?)\\s+(?:in|to|into|as)\\s+([^0-9]{1,30})$")
  static let amountPattern = try! NSRegularExpression(pattern: "[0-9]+(?:\\.[0-9]+)?")
}
