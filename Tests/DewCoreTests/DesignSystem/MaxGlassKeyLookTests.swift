import simd
import XCTest
@testable import DewCore

/// Max glass's colour constants and key look (`MaxGlassColour`, `MaxGlassRecipe`, `MaxGlassKeyLook`): run 4's
/// constants by default, and `--dew-glass-test=oldcolour` (`.before`) exactly the formulas before run 4 (the key map
/// lifted 0.065 in light, a non-key window's dark glass saturated 1.085, the light one without the lift), and the four
/// colour sets ⌃⌥⌘C cycles (c3, c2, c1, old).
/// Runs with `make test` (and the lab's `make test GLASS=lab`).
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

  func testC3IsTheDefault() {
    XCTAssertEqual(C.constants, .run4Spatial)   // unit tests run without --dew-glass-test=oldcolour
    XCTAssertEqual(C.constants.maps, .run4)     // drawing c2's maps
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
    for set in C.Constants.allCases {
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
    XCTAssertEqual(C.cube(size: size, dark: true), C.cube(size: size, dark: true, key: true, .run4))   // c3's are c2's
    XCTAssertNotEqual(C.cube(size: size, dark: false, key: true, .run4), C.cube(size: size, dark: false, key: true, .before))
  }

  // MARK: The colour sets (⌃⌥⌘C, `--dew-glass-colour=`)

  func testColourSetParsing() {
    XCTAssertEqual(C.Constants.parse("c3"), .run4Spatial)
    XCTAssertEqual(C.Constants.parse(" C3 "), .run4Spatial)
    XCTAssertEqual(C.Constants.parse("c2"), .run4)
    XCTAssertEqual(C.Constants.parse("c1"), .run4Exact)
    XCTAssertEqual(C.Constants.parse("old"), .before)
    XCTAssertEqual(C.Constants.parse(" OLD "), .before)
    XCTAssertEqual(C.Constants.parse("C1"), .run4Exact)
    for bad in ["", "c4", "c0", "run4", "spatial", "before", "c3,c2"] { XCTAssertNil(C.Constants.parse(bad), bad) }
    XCTAssertEqual(C.Constants.launch(asked: nil, tests: []), .run4Spatial)
    XCTAssertEqual(C.Constants.launch(asked: "c3", tests: []), .run4Spatial)
    XCTAssertEqual(C.Constants.launch(asked: "c2", tests: []), .run4)
    XCTAssertEqual(C.Constants.launch(asked: "c1", tests: []), .run4Exact)
    XCTAssertEqual(C.Constants.launch(asked: "old", tests: []), .before)
    XCTAssertEqual(C.Constants.launch(asked: nil, tests: ["oldcolour"]), .before)   // --dew-glass-test=oldcolour = old
    XCTAssertEqual(C.Constants.launch(asked: "c2", tests: ["oldcolour"]), .run4)    // the colour argument wins
    XCTAssertEqual(C.Constants.launch(asked: "c3", tests: ["oldcolour"]), .run4Spatial)
    XCTAssertEqual(C.Constants.launch(asked: "nonsense", tests: []), .run4Spatial)
    XCTAssertEqual(C.Constants.launch(asked: "nonsense", tests: ["oldcolour", "closetrace"]), .before)
    // --dew-glass-test=spatial (live glass's trial backdrop) doesn't pick a set: c3 stays the default, c2 still asked.
    XCTAssertEqual(C.Constants.launch(asked: nil, tests: ["spatial"]), .run4Spatial)
    XCTAssertEqual(C.Constants.launch(asked: "c2", tests: ["spatial"]), .run4)
    XCTAssertEqual(C.launchConstants, .run4Spatial)   // unit tests run with neither argument
  }

  func testColourSetCycleAndNames() {
    XCTAssertEqual(C.Constants.run4Spatial.next, .run4)
    XCTAssertEqual(C.Constants.run4.next, .run4Exact)
    XCTAssertEqual(C.Constants.run4Exact.next, .before)
    XCTAssertEqual(C.Constants.before.next, .run4Spatial)
    // From the default, four presses: c3 → c2 → c1 → old → c3, every set once.
    var seen = [C.launchConstants], set = C.launchConstants
    for _ in 0..<4 { set = set.next; seen.append(set) }
    XCTAssertEqual(seen.map(\.rawValue), ["c3", "c2", "c1", "old", "c3"])
    XCTAssertEqual(C.Constants.allCases.map(\.rawValue), ["c3", "c2", "c1", "old"])
    // The toasts, numbered as the keys step: c3's says it's the same as 2 outside the desktop
    // picture, where it draws as c2.
    XCTAssertEqual(C.Constants.allCases.map(\.title), ["1 new", "2 copy 3's", "3 middle: your pick", "4 old"])
  }

  @MainActor func testColourToastSaysC3IsC2OutsideTheDesktopPicture() {
    for set in C.Constants.allCases { XCTAssertEqual(MaxGlassColourSet.title(set, shows: "wallpaper"), set.title) }
    // Another style, or the desktop picture's style where the window's desktop can't be drawn (live glass) or Reduce
    // Transparency is on (solid): what the window shows decides.
    for shows in ["live", "apple", "plain", "solid"] {
      XCTAssertEqual(MaxGlassColourSet.title(.run4Spatial, shows: shows), "1 new: same as 2 in this style")
      for set in [C.Constants.run4, .run4Exact, .before] { XCTAssertEqual(MaxGlassColourSet.title(set, shows: shows), set.title) }
    }
  }

  /// c2's constants as committed in 4a64e1bcf, c1's in bb97dfe47 (first rows and last values): each set's map and live
  /// chain take exactly its own source's numbers.
  func testEachSetsMapIsItsSourceConstants() {
    // The picture's map, light and dark key: c2 (4a64e1bcf) and c1 (bb97dfe47).
    XCTAssertEqual(C.channel(dark: false, key: true, .run4).matrix[0], [0.56185, -0.5362, -0.00093, 0.19378])
    XCTAssertEqual(C.channel(dark: false, key: true, .run4).after[2], [0.09384, 0.89779, 1.29784, -0.15907])
    XCTAssertEqual(C.channel(dark: true, key: true, .run4).matrix[0], [0.94018, -0.99835, 0.01628, 0.32028])
    XCTAssertEqual(C.channel(dark: true, key: true, .run4).curves[2].last, 2.80595)
    XCTAssertEqual(C.channel(dark: false, key: true, .run4Exact).matrix[0], [0.41366, -0.52397, 0.03435, 0.27208])
    XCTAssertEqual(C.channel(dark: false, key: true, .run4Exact).after[2], [-0.02341, 0.91645, 1.12617, -0.18207])
    XCTAssertEqual(C.channel(dark: true, key: true, .run4Exact).matrix[0], [0.93139, -0.98177, 0.00815, 0.31824])
    XCTAssertEqual(C.channel(dark: true, key: true, .run4Exact).curves[2].last, 3.3899)
    // Non-key looks: the same in c1 and c2 (c2's refit changed only the key looks).
    for dark in [false, true] {
      let c1 = C.channel(dark: dark, key: false, .run4Exact), c2 = C.channel(dark: dark, key: false, .run4)
      XCTAssertEqual(c1.matrix, c2.matrix)
      XCTAssertEqual(c1.curves, c2.curves)
      XCTAssertEqual(c1.after, c2.after)
    }
    XCTAssertEqual(C.channel(dark: false, key: false, .run4Exact).matrix[0], [0.48224, -0.58038, 0.04046, 0.26484])
    XCTAssertEqual(C.channel(dark: true, key: false, .run4Exact).after[0], [1.47163, 1.75062, -0.06, 0.54246])
    // The live chain: c1's light key face and stage (bb97dfe47), c2's (4a64e1bcf); the rest shared.
    XCTAssertEqual(MaxGlassRecipe.face(dark: false, key: true, .run4).matrix[0], [0.5559, -0.69979, 0.00125, 0.5322])
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: true, .run4)?[0], [1.46014, 0.72249, -0.0193, -0.2498])
    XCTAssertEqual(MaxGlassRecipe.face(dark: false, key: true, .run4Exact).matrix[0], [0.57008, -0.6323, -0.00337, 0.56677])
    XCTAssertEqual(MaxGlassRecipe.face(dark: false, key: true, .run4Exact).curves[2], [0.00002, 0.36564, 0.66244, 0.9675])
    XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: false, key: true, .run4Exact)?[0], [1.4505, 0.6613, -0.08168, -0.3178])
    for (dark, key) in [(false, false), (true, true), (true, false)] {
      let c1 = MaxGlassRecipe.face(dark: dark, key: key, .run4Exact), c2 = MaxGlassRecipe.face(dark: dark, key: key, .run4)
      XCTAssertEqual(c1.matrix, c2.matrix, "dark \(dark) key \(key)")
      XCTAssertEqual(c1.curves, c2.curves, "dark \(dark) key \(key)")
      XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: dark, key: key, .run4Exact),
                     MaxGlassRecipe.afterCurves(dark: dark, key: key, .run4), "dark \(dark) key \(key)")
    }
    // The map follows each set's chain, and old is the map before run 4.
    for set in [C.Constants.run4, .run4Exact] {
      for c in samples {
        for dark in [false, true] {
          for key in [false, true] {
            let m = C.channel(dark: dark, key: key, set)
            let z = C.affine(c, m.matrix)
            let y = SIMD3(interpolate(z.x, C.lightKnots, m.curves[0]), interpolate(z.y, C.lightKnots, m.curves[1]),
                          interpolate(z.z, C.lightKnots, m.curves[2]))
            XCTAssertEqual(C.map(c, dark: dark, key: key, set), simd_clamp(C.affine(y, m.after), .zero, .one),
                           "\(set) \(c) dark \(dark) key \(key)")
          }
        }
      }
    }
    XCTAssertEqual(C.map([0.9, 0.2, 0.1], dark: false, key: true, .before), beforeMap([0.9, 0.2, 0.1], dark: false, key: true))
    // c2, c1 and old draw three different key looks (c3's per-colour maps are c2's).
    for dark in [false, true] {
      let looks = [C.Constants.run4, .run4Exact, .before].map { C.cube(size: 3, dark: dark, key: true, $0) }
      XCTAssertEqual(Set(looks).count, 3, "dark \(dark)")
    }
  }

  /// c3 = c2 + the desktop picture's two blurs: live glass (every look) and the per-colour maps are c2's exactly, so
  /// its pixels can't change; only the desktop picture's key look takes `MaxGlassSpatial.picture`.
  func testC3IsC2PlusTheDesktopPicturesTwoBlurs() {
    XCTAssertEqual(C.Constants.allCases.map(\.maps), [.run4, .run4, .run4Exact, .before])
    XCTAssertEqual(C.Constants.allCases.filter(\.twoBlurPicture), [.run4Spatial])
    for dark in [false, true] {
      for key in [false, true] {
        let c3 = MaxGlassRecipe.face(dark: dark, key: key, .run4Spatial), c2 = MaxGlassRecipe.face(dark: dark, key: key, .run4)
        XCTAssertEqual(c3.blurRadius, c2.blurRadius)
        XCTAssertEqual(c3.matrix, c2.matrix)
        XCTAssertEqual(c3.curves, c2.curves)
        XCTAssertEqual(MaxGlassRecipe.afterCurves(dark: dark, key: key, .run4Spatial),
                       MaxGlassRecipe.afterCurves(dark: dark, key: key, .run4))
        XCTAssertEqual(C.cube(size: 5, dark: dark, key: key, .run4Spatial), C.cube(size: 5, dark: dark, key: key, .run4))
        for c in samples { XCTAssertEqual(C.map(c, dark: dark, key: key, .run4Spatial), C.map(c, dark: dark, key: key, .run4)) }
        // Live glass's second backdrop: never without --dew-glass-test=spatial (unit tests run without it).
        for set in C.Constants.allCases { XCTAssertNil(MaxGlassSpatial.live(dark: dark, key: key, set)) }
        // The desktop picture: two blurs in c3's key look only.
        for set in [C.Constants.run4, .run4Exact, .before] { XCTAssertNil(MaxGlassSpatial.picture(dark: dark, key: key, set)) }
        XCTAssertEqual(MaxGlassSpatial.picture(dark: dark, key: key, .run4Spatial) != nil, key, "dark \(dark) key \(key)")
      }
    }
    XCTAssertFalse(MaxGlassSpatial.liveTrial)
    // Light glazes each blur through its own cube, dark mixes the blurs into one (the trial's shapes).
    XCTAssertEqual(MaxGlassSpatial.picture(dark: false, key: true, .run4Spatial)?.cubes.count, 2)
    XCTAssertEqual(MaxGlassSpatial.picture(dark: true, key: true, .run4Spatial)?.cubes.count, 1)
    // A flat colour behind (a yellow): c3's key look is its own fit, not c2's map.
    let yellow = SIMD3<Double>(0.98, 0.84, 0.22)
    for dark in [false, true] {
      let two = MaxGlassSpatial.picture(dark: dark, key: true, .run4Spatial)!.flat(yellow)
      XCTAssertNotEqual(two, C.map(yellow, dark: dark, key: true, .run4), "dark \(dark)")
    }
  }

  func testWhichWindowsLookKey() {
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, windowIsMain: true, appActive: true))
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: true, appActive: true))   // its panel is key
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, windowIsMain: false, appActive: false))  // a key panel
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: false, appActive: true)) // the rig's non-key
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, windowIsMain: true, appActive: false)) // app in the background
  }
}
