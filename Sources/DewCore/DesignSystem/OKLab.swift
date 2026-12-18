import Foundation

/// A color in OKLCH (Björn Ottosson's OKLab, in polar form): `l` lightness 0 to 1, `c` chroma (how much color), `h` hue
/// in degrees. Equal steps of `l` look like equal steps of lightness, at any hue, which is why the foundation's levels
/// are stepped here (`ColorLevels`).
public struct OKLCH: Hashable, Sendable {
  public var l: Double
  public var c: Double
  public var h: Double
  public init(l: Double, c: Double, h: Double) { self.l = l; self.c = c; self.h = h }
}

extension RGBA {
  /// OKLab of the color as sRGB (alpha ignored).
  public var oklab: (l: Double, a: Double, b: Double) {
    func linear(_ c: Double) -> Double {
      let c = Swift.min(1, Swift.max(0, c))
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    let r = linear(self.r), g = linear(self.g), b = linear(self.b)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
  }

  /// OKLCH of the color (alpha ignored). A gray's hue is 0.
  public var oklch: OKLCH {
    let lab = oklab
    let c = (lab.a * lab.a + lab.b * lab.b).squareRoot()
    var h = atan2(lab.b, lab.a) * 180 / .pi
    if h < 0 { h += 360 }
    return OKLCH(l: lab.l, c: c, h: c < 1e-9 ? 0 : h)
  }

  /// How far apart two colors look (OKLab distance, alpha ignored): about 0.02 is a just visible step.
  public func oklabDistance(to other: RGBA) -> Double {
    let x = oklab, y = other.oklab
    return ((x.l - y.l) * (x.l - y.l) + (x.a - y.a) * (x.a - y.a) + (x.b - y.b) * (x.b - y.b)).squareRoot()
  }

  /// `oklch` in sRGB. One outside sRGB keeps its lightness and hue and loses chroma, the least it takes to fit.
  public init(oklch: OKLCH, alpha: Double = 1) {
    func convert(_ c: Double) -> (r: Double, g: Double, b: Double) {
      let a = c * cos(oklch.h * .pi / 180), b = c * sin(oklch.h * .pi / 180)
      let l = pow(oklch.l + 0.3963377774 * a + 0.2158037573 * b, 3)
      let m = pow(oklch.l - 0.1055613458 * a - 0.0638541728 * b, 3)
      let s = pow(oklch.l - 0.0894841775 * a - 1.2914855480 * b, 3)
      return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
              -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
              -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }
    func fits(_ v: (r: Double, g: Double, b: Double)) -> Bool {
      [v.r, v.g, v.b].allSatisfy { $0 >= -1e-6 && $0 <= 1 + 1e-6 }
    }
    var linear = convert(Swift.max(0, oklch.c))
    if !fits(linear) {
      var low = 0.0, high = Swift.max(0, oklch.c)
      for _ in 0..<24 {
        let middle = (low + high) / 2
        if fits(convert(middle)) { low = middle } else { high = middle }
      }
      linear = convert(low)
    }
    func encode(_ c: Double) -> Double {
      let c = Swift.min(1, Swift.max(0, c))
      return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
    self.init(r: encode(linear.r), g: encode(linear.g), b: encode(linear.b), a: alpha)
  }
}
