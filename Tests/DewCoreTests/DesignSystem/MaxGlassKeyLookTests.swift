#if DEW_MAX_GLASS
import simd
import XCTest
@testable import DewCore

/// Max glass's colour constants and key look (`MaxGlassColour`, `MaxGlassRecipe`, `MaxGlassKeyLook`): run 4's
/// constants by default, and `--dew-glass-test=oldcolour` (`.before`) exactly the formulas before run 4 (the key map
/// lifted 0.065 in light, a non-key window's dark glass saturated 1.085, the light one without the lift).
/// Runs with `make test GLASS=max`.
final class MaxGlassKeyLookTests: XCTestCase {
  private let samples: [SIMD3<Double>] = [[0, 0, 0], [1, 1, 1], [0.5, 0.5, 0.5], [0.9, 0.2, 0.1], [0.1, 0.6, 0.3],
                                          [0.2, 0.3, 0.95], [0.7, 0.7, 0.2], [0.35, 0.1, 0.5], [0.95, 0.73, 0.27]]
  private typealias C = MaxGlassColour

  private func chroma(_ v: SIMD3<Double>) -> Double {
    let luma = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
    return simd_length(v - SIMD3(repeating: luma))
  }

  private func interpolate(_ x: Double, _ knots: [Double], _ values: [Double]) -> Double {
    if x <= knots[0] { return values[0] }
    for i in 1..<knots.count where x <= knots[i] {
      return values[i - 1] + (x - knots[i - 1]) / (knots[i] - knots[i - 1]) * (values[i] - values[i - 1])
    }
    return values[values.count - 1]
  }

  /// The map before run 4, written out as it was.
  private func beforeMap(_ c: SIMD3<Double>, dark: Bool, key: Bool) -> SIMD3<Double> {
    if dark {
      let z = C.affine(c, C.Before.darkMatrix)
      let luma = min(1, max(0, 0.2126 * z.x + 0.7152 * z.y + 0.0722 * z.z))
      let out = simd_clamp(z + SIMD3(repeating: interpolate(luma, C.darkLumaKnots, C.Before.darkLumaCurve) - luma), .zero, .one)
      return key ? out : simd_clamp(C.affine(out, C.saturationMatrix(C.Before.nonKeyDarkSaturationPicture)), .zero, .one)
    }
    let z = C.affine(c, C.Before.lightMatrix)
    let curves = C.Before.lightCurves
    return simd_clamp(SIMD3(interpolate(z.x, C.lightKnots, curves[0]), interpolate(z.y, C.lightKnots, curves[1]),
                            interpolate(z.z, C.lightKnots, curves[2])) + SIMD3(repeating: key ? C.Before.lightLift : 0),
                      .zero, .one)
  }

  func testRun4IsTheDefault() {
    XCTAssertEqual(C.constants, .run4)   // unit tests run without --dew-glass-test=oldcolour
  }

  func testOldColourIsExactlyTheMapBefore() {
    for c in samples {
      for dark in [false, true] {
        for key in [false, true] {
          XCTAssertEqual(C.map(c, dark: dark, key: key, .before), beforeMap(c, dark: dark, key: key), "\(c) dark \(dark) key \(key)")
        }
      }
    }
    XCTAssertEqual(C.Before.lightLift, 0.065)
    XCTAssertEqual(C.Before.nonKeyDarkSaturationPicture, 1.085)
  }

  func testOldColourLiveChainIsTheChainBefore() {
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: true, .before), [[1, 0, 0, 0.065], [0, 1, 0, 0.065], [0, 0, 1, 0.065]])
    XCTAssertNil(MaxGlassRecipe.afterCurves(dark: true, key: true, .before))
    XCTAssertNil(MaxGlassRecipe.afterCurves(dark: false, key: false, .before))
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: true, key: false, .before), C.saturationMatrix(1.055))
    for dark in [false, true] {
      let key = MaxGlassRecipe.face(dark: dark, key: true, .before), nonKey = MaxGlassRecipe.face(dark: dark, key: false, .before)
      XCTAssertEqual(key.matrix, nonKey.matrix)
      XCTAssertEqual(key.curves, nonKey.curves)
    }
    XCTAssertEqual(MaxGlassRecipe.face(dark: false, key: true, .before).matrix[0], [0.7083, -0.29546, -0.03637, 0.5612])
    XCTAssertEqual(MaxGlassRecipe.face(dark: true, key: true, .before).curves[1], [0, 0.23351, 1, 0.23482])
  }

  func testRun4LiveChain() {
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: true), MaxGlassRecipe.Run4.lightKeyAfter)
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: false), MaxGlassRecipe.Run4.lightNonKeyAfter)
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: true, key: true), MaxGlassRecipe.Run4.darkKeyAfter)
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: true, key: false), MaxGlassRecipe.Run4.darkNonKeyAfter)
    // No new stage: a look has an after-curves matrix only where it had one before run 4.
    for dark in [false, true] {
      for key in [false, true] {
        let had = MaxGlassRecipe.afterCurves(dark: dark, key: key, .before) != nil
        if !had { XCTAssertNil(MaxGlassRecipe.afterCurves(dark: dark, key: key), "dark \(dark) key \(key)") }
        let face = MaxGlassRecipe.face(dark: dark, key: key)
        XCTAssertEqual(face.matrix.count, 3)
        XCTAssertTrue(face.matrix.allSatisfy { $0.count == 4 })
        XCTAssertTrue(face.curves.allSatisfy { $0.count == 4 && $0.allSatisfy { (0...1).contains($0) } })
        XCTAssertEqual(face.blurRadius, dark ? C.darkBlur : C.lightBlur)
      }
    }
  }

  func testRun4MapIsTheConstantsChain() {
    for c in samples {
      for dark in [false, true] {
        for key in [false, true] {
          let m = C.channel(dark: dark, key: key)
          let z = C.affine(c, m.matrix)
          let y = SIMD3(interpolate(z.x, C.lightKnots, m.curves[0]), interpolate(z.y, C.lightKnots, m.curves[1]),
                        interpolate(z.z, C.lightKnots, m.curves[2]))
          XCTAssertEqual(C.map(c, dark: dark, key: key), simd_clamp(C.affine(y, m.after), .zero, .one), "\(c) dark \(dark) key \(key)")
        }
      }
    }
    // Light uses `light(key:)`'s constants in both sets; dark run 4 its own.
    XCTAssertEqual(C.channel(dark: false, key: true).after, C.Run4.lightKey.after)
    XCTAssertEqual(C.channel(dark: true, key: false).matrix, C.Run4.darkNonKey.matrix)
  }

  func testSaturationKeepsGreysAndScalesColour() {
    let m = C.saturationMatrix(1.075)
    for row in m { XCTAssertEqual(row[0] + row[1] + row[2], 1, accuracy: 1e-12); XCTAssertEqual(row[3], 0) }
    let grey = SIMD3<Double>(repeating: 0.4)
    XCTAssertEqual(simd_distance(C.affine(grey, m), grey), 0, accuracy: 1e-12)
    let c = SIMD3<Double>(0.5, 0.3, 0.2)
    XCTAssertEqual(chroma(C.affine(c, m)), 1.075 * chroma(c), accuracy: 1e-12)
    XCTAssertEqual(C.saturationMatrix(1), [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]])
  }

  func testCubeFollowsTheMap() {
    let size = 3
    for set in [C.Constants.before, .run4] {
      for (dark, key) in [(true, false), (false, true), (false, false), (true, true)] {
        let cube = C.cube(size: size, dark: dark, key: key, set)
        let floats = cube.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(floats.count, size * size * size * 4)
        // Entry (r 1, g 0, b 2): index r + size·(g + size·b).
        let i = (1 + size * (0 + size * 2)) * 4
        let expected = C.map([0.5, 0, 1], dark: dark, key: key, set)
        XCTAssertEqual(Double(floats[i]), expected.x, accuracy: 1e-6)
        XCTAssertEqual(Double(floats[i + 1]), expected.y, accuracy: 1e-6)
        XCTAssertEqual(Double(floats[i + 2]), expected.z, accuracy: 1e-6)
      }
    }
    XCTAssertEqual(C.cube(size: size, dark: true), C.cube(size: size, dark: true, key: true, .run4))
    XCTAssertNotEqual(C.cube(size: size, dark: false, key: true, .run4), C.cube(size: size, dark: false, key: true, .before))
  }

  func testWhichWindowsLookKey() {
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, windowIsMain: true, appActive: true))
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: true, appActive: true))   // its panel is key
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, windowIsMain: false, appActive: false))  // a key panel
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: false, appActive: true)) // the rig's non-key
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: true, appActive: false)) // app in the background
  }
}
#endif
