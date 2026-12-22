import XCTest
@testable import DewCore

final class DefaultBrowserNudgeWordsTests: XCTestCase {
  /// The line ends in the default browser's everyday name, or in "another browser" where macOS gives none.
  func testNamesTheDefaultBrowserAsPeopleSayIt() {
    let cases: [(name: String?, said: String)] = [
      ("Safari", "Safari"), ("Google Chrome", "Chrome"), ("Google Chrome Canary", "Chrome Canary"), ("Microsoft Edge", "Edge"),
      ("Brave Browser", "Brave"), ("Brave Browser Beta", "Brave Beta"), ("Firefox", "Firefox"), ("Arc", "Arc"),
      ("Browser", "Browser"), ("Google", "Google"), (nil, "another browser"), ("", "another browser"), (" ", "another browser"),
    ]
    for (name, said) in cases {
      let line = DefaultBrowserNudgeWords.line(browser: name)
      XCTAssertTrue(line.hasSuffix(" into \(said)"), "\(name ?? "no name"): \(line)")
    }
  }
}
