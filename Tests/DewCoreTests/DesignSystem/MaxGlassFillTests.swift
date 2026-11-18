import XCTest
import DewCore

/// Max glass's `--dew-glass-fill=` (`MaxGlass.Fill.parse`): one value for both appearances or `dark,light`,
/// clamped to 0…1, anything else ignored. Runs with `make test` (and the lab's `make test GLASS=lab`).
final class MaxGlassFillTests: XCTestCase {
  func testOneValueFillsBothAppearances() {
    XCTAssertEqual(MaxGlass.Fill.parse("0.6"), MaxGlass.Fill(dark: 0.6, light: 0.6))
  }

  func testDarkCommaLight() {
    let fill = MaxGlass.Fill.parse("0.6, 0.45")
    XCTAssertEqual(fill?.opacity(dark: true), 0.6)
    XCTAssertEqual(fill?.opacity(dark: false), 0.45)
  }

  func testClampsToZeroOne() {
    XCTAssertEqual(MaxGlass.Fill.parse("1.4,-0.2"), MaxGlass.Fill(dark: 1, light: 0))
  }

  func testIgnoresWhatDoesNotParse() {
    for text in ["", "abc", "0.6,", ",0.4", "0.1,0.2,0.3", "nan", "inf"] {
      XCTAssertNil(MaxGlass.Fill.parse(text), text)
    }
  }
}
