import XCTest
@testable import DewCore

/// `SoftHalf` is `Half` on Intel Macs, where Swift's `Float16` (`Half` on Apple silicon) isn't available, in the drawing
/// that must give RenderBox's bytes.
final class HalfTests: XCTestCase {
  /// `SoftHalf`'s values whose half is known, on every Mac (under Rosetta too): rounding at the edges of each range.
  func testKnownValues() {
    let cases: [(Double, UInt16)] = [
      (0, 0x0000), (-0.0, 0x8000), (1, 0x3C00), (-2, 0xC000), (0.5, 0x3800),
      (65504, 0x7BFF), (65519.99, 0x7BFF), (65520, 0x7C00), (1e10, 0x7C00), (-1e10, 0xFC00),  // largest, then infinity
      (0x1p-14, 0x0400), (0x1p-24, 0x0001), (0x1p-25, 0x0000), (0x1.8p-25, 0x0001), (0x1.8p-24, 0x0002),  // subnormals
      (1 + 0x1p-11, 0x3C00), (1 + 3 * 0x1p-11, 0x3C02), (1 + 0x1p-11 + 0x1p-40, 0x3C01),  // ties to even, and just past
      (0x1.ffcp-15, 0x0400), (0x1.ff4p-15, 0x03FE),  // ties at the subnormals' top: up into the smallest normal, and down
    ]
    for (value, bits) in cases {
      XCTAssertEqual(SoftHalf(value).bitPattern, bits, "Double \(value)")
      if Double(Float(value)) == value {
        XCTAssertEqual(SoftHalf(Float(value)).bitPattern, bits, "Float \(value)")
      }
      if bits & 0x7C00 != 0x7C00 {
        XCTAssertEqual(Double(SoftHalf(bitPattern: bits)), Double(SoftHalf(value)), "back from \(String(bits, radix: 16))")
      }
    }
    XCTAssertEqual(SoftHalf(Float.infinity).bitPattern, 0x7C00)
    XCTAssertEqual(SoftHalf(-Double.infinity).bitPattern, 0xFC00)
    XCTAssertTrue(Float(SoftHalf(Float.nan)).isNaN)
    XCTAssertTrue(Double(SoftHalf(Double.nan)).isNaN)
    // A difference rounds once.
    XCTAssertEqual((SoftHalf(1.0) - SoftHalf(0x1p-11)).bitPattern, 0x3BFF)
    XCTAssertEqual((SoftHalf(2048.0) - SoftHalf(0.5)).bitPattern, SoftHalf(2048.0).bitPattern)  // 2047.5: a tie, to even
  }

  #if arch(arm64)
  /// Every half to `Float` and `Double`, and the narrowing at every half's rounding edge (each midpoint between two
  /// neighboring halves, and the value just either side of it, in `Float` and in `Double`), and differences match
  /// native `Float16` bit for bit: `Half` is the one on Apple silicon, the other on Intel Macs.
  func testMatchesFloat16() {
    for bits in 0...UInt16.max {
      let native = Float16(bitPattern: bits), soft = SoftHalf(bitPattern: bits)
      XCTAssertEqual(Float(soft).bitPattern, Float(native).bitPattern, "to Float: \(String(bits, radix: 16))")
      XCTAssertEqual(Double(soft).bitPattern, Double(native).bitPattern, "to Double: \(String(bits, radix: 16))")
    }
    var floats: [Float] = [.infinity, .greatestFiniteMagnitude, .leastNonzeroMagnitude, .leastNormalMagnitude, 0,
                           .nan, Float(bitPattern: 0x7FBF_E000), Float(bitPattern: 0x7FC0_2001)]
    var doubles: [Double] = [.infinity, .greatestFiniteMagnitude, .leastNonzeroMagnitude, .leastNormalMagnitude, 0,
                             .nan, Double(bitPattern: 0x7FF7_FC00_0000_0000), Double(bitPattern: 0x7FF8_0400_0000_0001)]
    for bits in UInt16(0)...0x7BFF {
      let low = Float(SoftHalf(bitPattern: bits)), high = bits == 0x7BFF ? 65536 : Float(SoftHalf(bitPattern: bits + 1))
      let middle = (low + high) / 2  // exact: a half's neighbors need one more bit
      floats += [low, middle, middle.nextDown, middle.nextUp]
      doubles += [Double(middle), Double(middle).nextDown, Double(middle).nextUp]
    }
    // A spread of every exponent and fraction.
    floats += stride(from: UInt32(0), through: 0x7FFF_FFFF, by: 65_521).map { Float(bitPattern: $0) }
    for value in floats + floats.map({ -$0 }) {
      XCTAssertEqual(SoftHalf(value).bitPattern, Float16(value).bitPattern, "Float \(value) (\(String(value.bitPattern, radix: 16)))")
    }
    for value in doubles + doubles.map({ -$0 }) {
      XCTAssertEqual(SoftHalf(value).bitPattern, Float16(value).bitPattern, "Double \(value) (\(String(value.bitPattern, radix: 16)))")
    }
    for a in stride(from: UInt16(0), through: 0xFFFF, by: 251) {
      for b in stride(from: UInt16(3), through: 0xFFFF, by: 257) {
        let native = Float16(bitPattern: a) - Float16(bitPattern: b), soft = SoftHalf(bitPattern: a) - SoftHalf(bitPattern: b)
        // A NaN that comes out is a NaN, that's all (`SoftHalf`'s `-`): the drawing never makes one.
        if native.isNaN, Float(soft).isNaN { continue }
        XCTAssertEqual(soft.bitPattern, native.bitPattern, "\(String(a, radix: 16)) − \(String(b, radix: 16))")
      }
    }
  }
  #endif
}
