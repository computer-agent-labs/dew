#if DEW_MAX_GLASS
import Foundation
import simd

/// How Apple's Liquid Glass maps the colour behind it, fitted from captures of `glassEffect(.regular)` over a 136-colour
/// test pattern (125 colours + an 11-step grey ramp, 80 pt patches; a test Mac, macOS 27.0, Display P3,
/// 2026-11-12). Values are in the display's (gamma-encoded) colour space.
/// Light: an affine matrix, then a curve per channel (patch error after Dew's 65 % fill: max 3.0, mean 0.5 of 255).
/// Dark: an affine matrix, then every channel shifted by a curve of the luma (after the 85 % fill: max 5.1, mean 0.9).
/// The blur before it: a gaussian of 12.9 pt (light) / 12.4 pt (dark), fitted through these curves from a step edge.
enum MaxGlassColour {
  static let lightBlur = 12.9
  static let darkBlur = 12.4
  /// Light glass the size of Dew's frame comes out lighter than the test panel the fit was made on: captured in the twin
  /// (the frame's sidebar, light, a still page, a test Mac), both our glass arms read 6 of 255 darker than
  /// Apple's under Dew's 65 % fill, the same on every row and channel. This lifts the glass by that much (6 / 0.35).
  /// Dark read within 1.5 of 255 and needs none.
  static let lightLift = 0.065

  // MARK: A window that isn't key

  /// Apple's glass keeps more of the colour behind in a window that isn't key (or main in the active app,
  /// `MaxGlassKeyLook`): +8 % of the tint in dark, +28 % in light, pure glass (the colour rig's run 1,
  /// a test Mac, macOS 27.0, `NSGlassTintAmount` 0.511). Ours was the same key or not. Fitted on run 1's non-key
  /// captures (frame size, cube80 + Electric Blue, no fill), checked on the with-fill rows and in run 3:
  /// - dark: the key map, then a saturation step about Rec. 709 luma (greys stay put), one value per arm, because the
  ///   live chain and the picture's cube miss Apple a little differently;
  /// - light: the key map without the frame-size lift (Apple's non-key light glass is the 12 Nov fit itself).
  /// The key constants are untouched. The picture's value was moved from run 1's fit (1.075) after run 3's captures,
  /// where its 8-bit cube came out slightly less colourful than the prediction.
  static let nonKeyDarkSaturationLive = 1.055
  static let nonKeyDarkSaturationPicture = 1.085

  /// The saturation step as a 3×4 matrix (r, g, b weights and a bias per row): luma + s·(colour − luma).
  static func saturationMatrix(_ s: Double) -> [[Double]] {
    let luma = [0.2126, 0.7152, 0.0722]
    return (0..<3).map { row in (0..<3).map { col in (1 - s) * luma[col] + (row == col ? s : 0) } + [0] }
  }

  /// The colour behind → our glass's colour, before the fill. `key` false: the non-key look (above), with the
  /// picture's saturation value (the wallpaper glass's cube is built from this; the live chain has its own stage).
  static func map(_ rgb: SIMD3<Double>, dark: Bool, key: Bool = true) -> SIMD3<Double> {
    if dark {
      let z = affine(rgb, darkMatrix)
      let luma = min(1, max(0, 0.2126 * z.x + 0.7152 * z.y + 0.0722 * z.z))
      let shift = interpolate(luma, darkLumaKnots, darkLumaCurve) - luma
      let out = clamp(z + SIMD3(repeating: shift))
      return key ? out : clamp(affine(out, saturationMatrix(nonKeyDarkSaturationPicture)))
    }
    let z = affine(rgb, lightMatrix)
    return clamp(SIMD3(interpolate(z.x, lightKnots, lightCurves[0]), interpolate(z.y, lightKnots, lightCurves[1]),
                       interpolate(z.z, lightKnots, lightCurves[2])) + SIMD3(repeating: key ? lightLift : 0))
  }

  /// Rows: r, g, b weights and a bias.
  static let lightMatrix: [[Double]] = [[0.4819, -0.20609, -0.02116, 0.23583],
                   [-0.22421, 1.19421, -0.07608, 0.05008],
                   [-0.03927, -0.12941, 0.34042, 0.13164]]
  static let lightKnots: [Double] = [-0.2, -0.1, -0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1, 1.1, 1.2, 1.3, 1.4]
  static let lightCurves: [[Double]] = [[-0.23095, -0.05836, 0.11423, 0.28683, 0.45942, 0.63201, 0.79671, 0.97489, 1.01105, 0.96049, 0.90994, 0.85938, 0.80883, 0.75827, 0.70772, 0.65716, 0.60661],
                   [0.4204, 0.4661, 0.51181, 0.55751, 0.5994, 0.65364, 0.69633, 0.73887, 0.78697, 0.82607, 0.87425, 0.91732, 0.9632, 1.0136, 1.064, 1.11441, 1.16481],
                   [-0.42645, -0.13728, 0.15188, 0.44104, 0.68615, 0.96342, 1.01848, 0.93728, 0.85607, 0.77487, 0.69367, 0.61247, 0.53127, 0.45006, 0.36886, 0.28766, 0.20646]]
  static let darkMatrix: [[Double]] = [[0.77849, -0.40147, -0.05276, 0.24638],
                   [-0.11418, 0.4501, -0.03875, 0.23968],
                   [-0.14071, -0.38967, 0.84289, 0.26255]]
  static let darkLumaKnots: [Double] = [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1]
  static let darkLumaCurve: [Double] = [-0.73238, -0.39417, -0.05595, 0.28226, 0.43883, 0.49184, 0.42055, 0.34925, 0.27795, 0.20665, 0.13535]

  static func affine(_ v: SIMD3<Double>, _ m: [[Double]]) -> SIMD3<Double> {
    SIMD3(m[0][0] * v.x + m[0][1] * v.y + m[0][2] * v.z + m[0][3],
          m[1][0] * v.x + m[1][1] * v.y + m[1][2] * v.z + m[1][3],
          m[2][0] * v.x + m[2][1] * v.y + m[2][2] * v.z + m[2][3])
  }

  /// Piecewise-linear through (knots, values), held flat past the ends.
  private static func interpolate(_ x: Double, _ knots: [Double], _ values: [Double]) -> Double {
    if x <= knots[0] { return values[0] }
    for i in 1..<knots.count where x <= knots[i] {
      let t = (x - knots[i - 1]) / (knots[i] - knots[i - 1])
      return values[i - 1] + t * (values[i] - values[i - 1])
    }
    return values[values.count - 1]
  }

  private static func clamp(_ v: SIMD3<Double>) -> SIMD3<Double> { simd_clamp(v, .zero, .one) }

  /// A colour cube (`CIColorCubeWithColorSpace`'s data: RGBA floats, red fastest) of `size` steps per channel.
  static func cube(size: Int, dark: Bool, key: Bool = true) -> Data {
    var values = [Float]()
    values.reserveCapacity(size * size * size * 4)
    let step = 1 / Double(size - 1)
    for b in 0..<size {
      for g in 0..<size {
        for r in 0..<size {
          let out = map(SIMD3(Double(r) * step, Double(g) * step, Double(b) * step), dark: dark, key: key)
          values += [Float(out.x), Float(out.y), Float(out.z), 1]
        }
      }
    }
    return values.withUnsafeBufferPointer { Data(buffer: $0) }
  }
}
#endif
