#if DEW_MAX_GLASS
import simd
import XCTest
@testable import DewCore

/// The max glass twin's non-key look (`MaxGlassColour`, `MaxGlassRecipe.afterCurves`, `MaxGlassKeyLook`): the key
/// glass is exactly today's, a non-key window's dark glass is more colourful with greys kept, its light glass drops the
/// lift. Runs with `make test GLASS=max`.
final class MaxGlassKeyLookTests: XCTestCase {
  private let samples: [SIMD3<Double>] = [[0, 0, 0], [1, 1, 1], [0.5, 0.5, 0.5], [0.9, 0.2, 0.1], [0.1, 0.6, 0.3],
                                          [0.2, 0.3, 0.95], [0.7, 0.7, 0.2], [0.35, 0.1, 0.5]]

  private func chroma(_ v: SIMD3<Double>) -> Double {
    let luma = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
    return simd_length(v - SIMD3(repeating: luma))
  }

  func testKeyMapIsTodays() {
    for c in samples {
      XCTAssertEqual(MaxGlassColour.map(c, dark: true, key: true), MaxGlassColour.map(c, dark: true))
      XCTAssertEqual(MaxGlassColour.map(c, dark: false, key: true), MaxGlassColour.map(c, dark: false))
    }
    XCTAssertEqual(MaxGlassColour.cube(size: 5, dark: true, key: true), MaxGlassColour.cube(size: 5, dark: true))
    XCTAssertEqual(MaxGlassColour.cube(size: 5, dark: false, key: true), MaxGlassColour.cube(size: 5, dark: false))
  }

  func testSaturationKeepsGreysAndScalesColour() {
    let m = MaxGlassColour.saturationMatrix(1.075)
    for row in m { XCTAssertEqual(row[0] + row[1] + row[2], 1, accuracy: 1e-12); XCTAssertEqual(row[3], 0) }
    let grey = SIMD3<Double>(repeating: 0.4)
    XCTAssertEqual(simd_distance(MaxGlassColour.affine(grey, m), grey), 0, accuracy: 1e-12)
    let c = SIMD3<Double>(0.5, 0.3, 0.2)
    XCTAssertEqual(chroma(MaxGlassColour.affine(c, m)), 1.075 * chroma(c), accuracy: 1e-12)
    XCTAssertEqual(MaxGlassColour.saturationMatrix(1), [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]])
  }

  func testDarkNonKeyIsTheKeyMapSaturated() {
    for c in samples {
      let key = MaxGlassColour.map(c, dark: true)
      let nonKey = MaxGlassColour.map(c, dark: true, key: false)
      let expected = simd_clamp(MaxGlassColour.affine(key, MaxGlassColour.saturationMatrix(MaxGlassColour.nonKeyDarkSaturationPicture)),
                                .zero, .one)
      XCTAssertEqual(simd_distance(nonKey, expected), 0, accuracy: 1e-12, "\(c)")
      let unclamped = MaxGlassColour.affine(key, MaxGlassColour.saturationMatrix(MaxGlassColour.nonKeyDarkSaturationPicture))
      if unclamped == expected {   // nothing clipped: the colour is exactly that much further from its grey
        XCTAssertEqual(chroma(nonKey), MaxGlassColour.nonKeyDarkSaturationPicture * chroma(key), accuracy: 1e-12, "\(c)")
      }
    }
  }

  func testLightNonKeyDropsTheLift() {
    for c in samples {
      let key = MaxGlassColour.map(c, dark: false)
      let nonKey = MaxGlassColour.map(c, dark: false, key: false)
      for k in 0..<3 where key[k] < 1 && nonKey[k] > 0 {
        XCTAssertEqual(key[k] - nonKey[k], MaxGlassColour.lightLift, accuracy: 1e-12, "\(c) channel \(k)")
      }
    }
  }

  func testCubeFollowsTheNonKeyMap() {
    let size = 3
    let cube = MaxGlassColour.cube(size: size, dark: true, key: false)
    let floats = cube.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    XCTAssertEqual(floats.count, size * size * size * 4)
    // Entry (r 1, g 0, b 2): index r + size·(g + size·b).
    let i = (1 + size * (0 + size * 2)) * 4
    let expected = MaxGlassColour.map([0.5, 0, 1], dark: true, key: false)
    XCTAssertEqual(Double(floats[i]), expected.x, accuracy: 1e-6)
    XCTAssertEqual(Double(floats[i + 1]), expected.y, accuracy: 1e-6)
    XCTAssertEqual(Double(floats[i + 2]), expected.z, accuracy: 1e-6)
    XCTAssertNotEqual(cube, MaxGlassColour.cube(size: size, dark: true))
  }

  func testLiveChainsLastStage() {
    let l = MaxGlassColour.lightLift
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: true), [[1, 0, 0, l], [0, 1, 0, l], [0, 0, 1, l]])
    XCTAssertNil(MaxGlassRecipe.afterCurves(dark: true, key: true))
    XCTAssertNil(MaxGlassRecipe.afterCurves(dark: false, key: false))
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: true, key: false),
                   MaxGlassColour.saturationMatrix(MaxGlassColour.nonKeyDarkSaturationLive))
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
