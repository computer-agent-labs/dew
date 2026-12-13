import AppKit
import XCTest
@testable import DewCore

enum Appearances {
  static var light: NSAppearance { NSAppearance(named: .aqua)! }
  static var dark: NSAppearance { NSAppearance(named: .darkAqua)! }
}

/// Asserts `color` equals `hex` (RRGGBB) within `tolerance` levels per channel.
func assertHex(_ color: RGBA?, _ hex: String, tolerance: Int = 2, file: StaticString = #filePath, line: UInt = #line) {
  guard let color else { return XCTFail("nil color, expected \(hex)", file: file, line: line) }
  guard let expected = RGBA(hex: hex) else { return XCTFail("bad hex \(hex)", file: file, line: line) }
  let channels = [(color.r, expected.r), (color.g, expected.g), (color.b, expected.b)]
  for (actual, wanted) in channels where abs((actual * 255).rounded() - (wanted * 255).rounded()) > Double(tolerance) {
    return XCTFail("\(color.hex) != \(hex) (±\(tolerance))", file: file, line: line)
  }
}
