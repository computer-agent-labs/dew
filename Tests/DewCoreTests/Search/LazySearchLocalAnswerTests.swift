import XCTest
@testable import DewCore

/// Answers worked out on the Mac: each kind, and text that only looks like one gets none.
final class LazySearchLocalAnswerTests: XCTestCase {
  private let locale = Locale(identifier: "en_US")
  private let utc = TimeZone(identifier: "UTC")!
  /// Tuesday 10 November 2026, 18:00 UTC.
  private let now = Date(timeIntervalSince1970: 1_794_333_600)

  /// The answer, its spaces plain (macOS puts a narrow no-break space before AM and PM).
  private func answer(_ text: String) -> LazySearchLocalAnswer? {
    LazySearchLocalAnswer.answer(for: text, now: now, timeZone: utc, locale: locale).map {
      var answer = $0
      answer.value = answer.value.replacingOccurrences(of: "\u{202F}", with: " ")
      return answer
    }
  }

  func testSums() {
    XCTAssertEqual(answer("2+2")?.value, "4")
    XCTAssertEqual(answer("18*23")?.value, "414")
    XCTAssertEqual(answer("18 × 23")?.question, "18 × 23")
    XCTAssertEqual(answer("what is 18 times 23")?.value, "414")
    XCTAssertEqual(answer("(3 + 4) * 2")?.value, "14")
    XCTAssertEqual(answer("2^10")?.value, "1,024")
    XCTAssertEqual(answer("10 / 4")?.value, "2.5")
    XCTAssertEqual(answer("1,200 + 34")?.value, "1,234")
    XCTAssertEqual(answer("-3 + 5")?.value, "2")
    XCTAssertEqual(answer("200 * 15%")?.value, "30")
    XCTAssertEqual(answer("1/3 + 1/3")?.copyText, "0.666667")
  }

  func testPercentages() {
    let a = answer("15% of 240")
    XCTAssertEqual(a?.value, "36")
    XCTAssertEqual(a?.question, "15% of 240")
    XCTAssertEqual(a?.copyText, "36")
    XCTAssertEqual(answer("what's 12.5 percent of 80?")?.value, "10")
  }

  func testUnits() {
    XCTAssertEqual(answer("5 km in miles")?.value, "3.11 mi")
    XCTAssertEqual(answer("5 km in miles")?.copyText, "3.11")
    XCTAssertEqual(answer("72 f to c")?.value, "22.22°C")
    XCTAssertEqual(answer("100 g in oz")?.value, "3.53 oz")
    XCTAssertEqual(answer("how many ounces in a cup")?.value, "8 fl oz", "ounces of a volume are fluid ounces; a US cup")
    XCTAssertEqual(answer("how many cm in 2 feet")?.value, "60.96 cm")
    XCTAssertNil(answer("5 km in kg"), "not the same kind")
  }

  func testTemperatures() {
    XCTAssertEqual(answer("32 c in f")?.value, "89.6°F")
    XCTAssertEqual(answer("32 c in f")?.copyText, "89.6")
    XCTAssertEqual(answer("32c in f")?.value, "89.6°F", "no space after the number")
    XCTAssertEqual(answer("32°C to F")?.value, "89.6°F", "the degree sign, capitals")
    XCTAssertEqual(answer("-40 c in f")?.value, "-40°F", "below zero")
    XCTAssertEqual(answer("100 f to c")?.value, "37.78°C")
    XCTAssertEqual(answer("300 k in c")?.value, "26.85°C")
    XCTAssertNil(answer("how hot is 32 c in f"), "a sentence around it is a question, not a conversion")
  }

  func testCityTime() {
    let tokyo = answer("time in tokyo")
    XCTAssertEqual(tokyo?.value, "3:00 AM")
    XCTAssertEqual(tokyo?.question, "Tokyo · Wednesday")
    XCTAssertEqual(answer("what time is it in new york")?.value, "1:00 PM")
    XCTAssertEqual(answer("san francisco time")?.value, "10:00 AM")
    XCTAssertNil(answer("time in narnia"))
  }

  func testEachKindHasItsGlyph() {
    let glyphs = ["18 * 23": "function", "15% of 240": "percent", "5 km in miles": "ruler", "2 kg in lb": "scalemass",
                  "72 f in c": "thermometer.medium", "1 cup in ml": "drop", "60 mph in kph": "gauge.with.needle",
                  "time in tokyo": "globe", "days until christmas": "calendar"]
    for (text, glyph) in glyphs {
      XCTAssertEqual(answer(text)?.symbol, glyph, text)
    }
  }

  func testDaysUntil() {
    XCTAssertEqual(answer("days until christmas")?.value, "45 days")
    XCTAssertEqual(answer("how many days until new year")?.value, "52 days")
    XCTAssertEqual(answer("days until november 11")?.value, "1 day")
    XCTAssertEqual(answer("days until 10 nov")?.value, "Today")
    XCTAssertEqual(answer("days until november 9")?.value, "364 days", "already past: next year's")
  }

  func testWhatTheReviewFound() {
    XCTAssertEqual(answer("-2^2")?.value, "-4", "^ binds tighter than the minus")
    XCTAssertEqual(answer("2^-1")?.value, "0.5")
    XCTAssertEqual(answer("200+10%")?.value, "220", "a share of what's there, as Calculator has it")
    XCTAssertEqual(answer("200 - 10%")?.value, "180")
    XCTAssertEqual(answer("2 x 3")?.value, "6", "x with spaces is times")
    for text in ["+1 415 555 1234", "+44 20 7946 0958", "415 555 1234", "1-800-555-1234", "1920x1080", "0x10", "1,5+2",
                 "days until february 29", "days until feb 30"] {
      XCTAssertNil(answer(text), text)
    }
    XCTAssertEqual(answer("time in kolkata")?.value, "11:30 PM")
    XCTAssertEqual(answer("5 in to cm")?.value, "12.7 cm", "the last of in/to/as")
    XCTAssertEqual(answer("sf time")?.question, "San Francisco · Tuesday")
    XCTAssertEqual(answer("time in la")?.question, "Los Angeles · Tuesday")
  }

  func testNoDigitsADoubleDoesntHold() {
    XCTAssertEqual(answer("3^40")?.value, "1.215766546E19", "not …929,000")
    XCTAssertEqual(answer("12345678901234567*1")?.value, "1.23456789E16")
    XCTAssertEqual(answer("9^99")?.value, "2.951266543E94")
    XCTAssertEqual(answer("0.0000001*1")?.value, "1E-7", "not 0")
    XCTAssertEqual(answer("0.0000123*1")?.value, "0.0000123")
    XCTAssertEqual(answer("999999999999999+0")?.value, "999,999,999,999,999", "15 digits: in full")
    XCTAssertEqual(answer("12345678901234.56+0")?.value, "12,345,678,901,234.6", "within 15 significant digits")
  }

  func testTheRegionsNumbers() {
    let german = Locale(identifier: "de_DE")
    func de(_ text: String) -> String? { LazySearchLocalAnswer.answer(for: text, now: now, timeZone: utc, locale: german)?.value }
    XCTAssertEqual(de("1,5+2"), "3,5", "a decimal comma")
    XCTAssertEqual(de("1.200,5 + 1"), "1.201,5", "a grouping point")
    XCTAssertEqual(de("1,5 km in m"), "1.500 m")
    XCTAssertNil(de("1.5+2"), "a point that's neither")
    XCTAssertEqual(answer("1,200 + 34")?.value, "1,234", "US grouping")
  }

  func testTextThatOnlyLooksLikeOne() {
    for text in ["github", "2026", "15%", "3-4", "2026-11-10", "1/2", "555-1234", "v1.2", "iphone 18 reviews", "best of 2026",
                 "c++ tutorial", "time machine", "how many people live in tokyo", "x", "1x", "(", "2+", "10 / 0"] {
      XCTAssertNil(answer(text), text)
    }
  }

  func testNormalizedNumbersParity() {
    let us = Locale(identifier: "en_US")
    let de = Locale(identifier: "de_DE")
    // Non-numeric queries hit the digit fast path and return verbatim.
    for text in ["github", "how many ounces in a cup", "time in tokyo", "hello, world", ""] {
      XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers(text, locale: us), text, "US non-numeric: \(text)")
      XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers(text, locale: de), text, "DE non-numeric: \(text)")
    }
    // US grouping and ambiguous marks.
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("1,200 + 34", locale: us), "1200 + 34")
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("1,234,567.89", locale: us), "1234567.89")
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("2+2", locale: us), "2+2")
    XCTAssertNil(LazySearchLocalAnswer.normalizedNumbers("1,5+2", locale: us))
    XCTAssertNil(LazySearchLocalAnswer.normalizedNumbers("1,23", locale: us))
    // German grouping and decimal comma.
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("1,5+2", locale: de), "1.5+2")
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("1.200,5 + 1", locale: de), "1200.5 + 1")
    XCTAssertEqual(LazySearchLocalAnswer.normalizedNumbers("1.000.000", locale: de), "1000000")
    XCTAssertNil(LazySearchLocalAnswer.normalizedNumbers("1.5+2", locale: de))
  }
}
