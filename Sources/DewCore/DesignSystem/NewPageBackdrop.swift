import CoreGraphics
import Foundation

/// The new page / empty workspace background: one of seven, a different one each day (not the macOS desktop picture of
/// the day, whose loud pictures tint the whole window). Each has a light look and a dark partner; the window's
/// appearance picks one. Each look is a dithered picture (`BackdropArt`) over its soft CSS gradient (sRGB
/// interpolation), which shows only if the picture can't load. All are quiet on purpose: each
/// picture is softened and blended most of the way into the page's near white or near black, then dithered with an even 4 × 4 dot
/// pattern whose shades stay far enough apart to see, so the page reads as paper and the search and the carved mark
/// (`CarvedMark`) are what's on it.
public struct NewPageBackdrop: Equatable, Sendable {
  public var name: String
  public var light: Look
  public var dark: Look

  public init(name: String, light: Look, dark: Look) {
    self.name = name
    self.light = light
    self.dark = dark
  }

  public func look(dark isDark: Bool) -> Look { isDark ? dark : light }

  /// A gradient over a box: CSS `linear-gradient(<angle>deg, …)` or `radial-gradient(<rx>% <ry>% at <cx>% <cy>%, …)`.
  public struct Look: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
      /// CSS angle: 0 points up, 90 right, 180 down.
      case linear(degrees: Double)
      /// An ellipse centered at `center` with radii `radii`, both in fractions of the box (y down).
      case radial(center: CGPoint, radii: CGSize)
    }

    public var shape: Shape
    /// Along the gradient ray, 0...1; before the first and after the last the end colors carry on.
    public var stops: [ToolbarAppearance.Stop]
    /// The dithered picture drawn in place of the gradient (`BackdropArt`'s name); nil: the gradient.
    public let art: String?
    /// The box's average color: a gradient's on a 32 × 20 grid over a 16:10 box, `roundedToHPLuv` like a wallpaper's;
    /// a picture's is its own, unrounded (`BackdropArt.average`). Worked out once, as the top bar reads it on every
    /// redraw over a new page.
    public private(set) var average = RGBA(r: 0, g: 0, b: 0)

    public init(_ shape: Shape, _ stops: [(String, Double)], art: String? = nil) {
      self.shape = shape
      self.stops = stops.map { ToolbarAppearance.Stop(location: $0.1, color: RGBA(hex: $0.0) ?? RGBA(r: 0, g: 0, b: 0)) }
      self.art = art
      average = Self.average(of: self)
    }

    /// The picture, when this look has one and it ships.
    public var picture: BackdropArt? { art.flatMap(BackdropArt.named) }

    /// The color at gradient position `t` (0...1), mixed in encoded sRGB like CSS.
    public func color(at t: Double) -> RGBA { ToolbarAppearance.gradient(stops).color(at: t) }

    /// The gradient position of `point` in a `size` box (points, y down).
    public func position(of point: CGPoint, in size: CGSize) -> Double {
      switch shape {
      case .linear(let degrees):
        let (ray, length) = Self.ray(degrees: degrees, in: size)
        guard length > 0 else { return 0 }
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        return Double((dx * ray.dx + dy * ray.dy) / length) + 0.5
      case let .radial(center, radii):
        let rx = radii.width * size.width, ry = radii.height * size.height
        guard rx > 0, ry > 0 else { return 0 }
        let x = (point.x - center.x * size.width) / rx, y = (point.y - center.y * size.height) / ry
        return Double((x * x + y * y).squareRoot())
      }
    }

    /// The color drawn at `point` in a `size` box: the picture's dot there, else the gradient's.
    public func color(at point: CGPoint, in size: CGSize) -> RGBA {
      if let picture { return picture.color(at: point, in: size) }
      return color(at: position(of: point, in: size))
    }

    /// The colors under the top bar, which the controls are inked against (`ToolbarInk`, whose `strong` takes the worst
    /// of them). A gradient's: its top edge in a 16:10 box. A picture's: its dots from the top to the foot of the bar
    /// (about 40 pt of a 1600 pt-wide card, more of a narrow one's), for cards from 16:20 to 16:3, as the picture fills
    /// each shape differently.
    public var topBand: [RGBA] {
      guard let picture else {
        let box = CGSize(width: 16, height: 10)
        return (0...8).map { color(at: CGPoint(x: Double($0) / 8 * box.width, y: 0), in: box) }
      }
      return [20.0, 13, 10, 7, 3].flatMap { height in
        [0.05, 0.35, 0.8].flatMap { y in
          (0...16).map { picture.color(at: CGPoint(x: Double($0), y: y), in: CGSize(width: 16, height: height)) }
        }
      }
    }

    /// A linear gradient's ray in a `size` box: its unit direction and CSS gradient-line length (the line through the
    /// center whose ends' perpendiculars touch the box's corners).
    public static func ray(degrees: Double, in size: CGSize) -> (direction: CGVector, length: CGFloat) {
      let radians = degrees * .pi / 180
      let dx = CGFloat(sin(radians)), dy = CGFloat(-cos(radians))
      return (CGVector(dx: dx, dy: dy), abs(size.width * dx) + abs(size.height * dy))
    }

    private static func average(of look: Look) -> RGBA {
      if let picture = look.picture { return picture.average }
      let size = CGSize(width: 16, height: 10), columns = 32, rows = 20
      var r = 0.0, g = 0.0, b = 0.0
      for row in 0..<rows {
        for column in 0..<columns {
          let c = look.color(at: CGPoint(x: (Double(column) + 0.5) / Double(columns) * size.width,
                                         y: (Double(row) + 0.5) / Double(rows) * size.height), in: size)
          r += c.r; g += c.g; b += c.b
        }
      }
      let n = Double(columns * rows)
      return RGBA(r: r / n, g: g / n, b: b / n).roundedToHPLuv()
    }

    /// What Magic takes from it while it shows: the frame takes its average color; the accent stays the brand's.
    public var wallpaperColors: WallpaperColors { WallpaperColors(average: average) }

    /// The top bar over it takes light UI (dark symbols).
    public var prefersLightScheme: Bool { average.prefersLightScheme }
  }

  /// The frosted glass over the picture where words lie on it (a Dew Agent chat's tab, the Agents hub's pages: `NewPageFrost`):
  /// the picture blurred by `blurRadius`, under a veil toward the window's appearance, white in light and black in dark.
  /// One source for the view that draws it and the palette, whose frame takes the color the page then shows, not the
  /// raw lavender average, which over a warm desktop cancels to a flat gray-pink.
  public enum Frost {
    /// How far the blur spreads, in points: the dither's dots and the picture's small shapes gone, its large light kept.
    public static let blurRadius: CGFloat = 28
    /// How much of the veil lies over the blurred picture.
    public static func veilOpacity(dark: Bool) -> Double { dark ? 0.5 : 0.55 }
    /// `color` under the veil (a blur keeps a picture's average, so this is the frosted page's average).
    public static func veiled(_ color: RGBA, dark: Bool) -> RGBA {
      let veil = veilOpacity(dark: dark), to: Double = dark ? 0 : 1
      return RGBA(r: color.r * (1 - veil) + to * veil, g: color.g * (1 - veil) + to * veil, b: color.b * (1 - veil) + to * veil,
                  a: color.a)
    }
    /// A picture's colors as its frosted page shows them: the average under the veil, the rest as they are.
    public static func veiled(_ colors: WallpaperColors, dark: Bool) -> WallpaperColors {
      var frosted = colors
      frosted.average = colors.average.map { veiled($0, dark: dark) }
      return frosted
    }
  }

  // MARK: The set

  public static let lavenderSky = NewPageBackdrop(
    name: "Lavender to sky",
    light: Look(.linear(degrees: 160), [("CFC8FF", 0), ("DBE6FF", 1)], art: "backdrop-calm-clouds-light"),
    dark: Look(.linear(degrees: 160), [("1A1C32", 0), ("1D223B", 1)], art: "backdrop-calm-clouds-dark"))

  public static let wisps = NewPageBackdrop(
    name: "Wisps",
    light: Look(.linear(degrees: 110), [("FED0DA", 0), ("E6D8FB", 1)], art: "backdrop-calm-wisps-light"),
    dark: Look(.linear(degrees: 110), [("361D2A", 0), ("1F152C", 1)], art: "backdrop-calm-wisps-dark"))

  /// A sunrise (pale gold into paper), rising from below the bottom edge.
  public static let sunriseGlow = NewPageBackdrop(
    name: "Sunrise glow",
    light: Look(.radial(center: CGPoint(x: 0.5, y: 1.1), radii: CGSize(width: 1.2, height: 0.9)), [("FFDF9D", 0), ("FFF2D8", 0.7)],
               art: "backdrop-calm-sunrise-light"),
    dark: Look(.radial(center: CGPoint(x: 0.5, y: 1.1), radii: CGSize(width: 1.2, height: 0.9)), [("502E02", 0), ("1D1510", 0.72)],
              art: "backdrop-calm-sunrise-dark"))

  public static let mountains = NewPageBackdrop(
    name: "Mountains",
    light: Look(.linear(degrees: 180), [("DFD2FE", 0), ("C5B5E3", 1)], art: "backdrop-calm-mountains-light"),
    dark: Look(.linear(degrees: 180), [("1C152E", 0), ("231426", 1)], art: "backdrop-calm-mountains-dark"))

  public static let planet = NewPageBackdrop(
    name: "Planet",
    light: Look(.linear(degrees: 150), [("FFEBD8", 0), ("FFD1A6", 1)], art: "backdrop-calm-planet-light"),
    dark: Look(.linear(degrees: 150), [("181411", 0), ("3A1E09", 1)], art: "backdrop-calm-planet-dark"))

  public static let dusk = NewPageBackdrop(
    name: "Dusk",
    light: Look(.linear(degrees: 180), [("D2D6D9", 0), ("E4E0DC", 1)], art: "backdrop-calm-dusk-light"),
    dark: Look(.linear(degrees: 180), [("2A2E32", 0), ("3C3834", 1)], art: "backdrop-calm-dusk-dark"))

  public static let warmRim = NewPageBackdrop(
    name: "Warm rim",
    light: Look(.linear(degrees: 110), [("FFEACC", 0), ("FFD1AC", 1)], art: "backdrop-calm-rim-light"),
    dark: Look(.linear(degrees: 110), [("121218", 0), ("14151E", 1)], art: "backdrop-calm-rim-dark"))

  /// In the days' order, so neighbors differ in color.
  public static let all: [NewPageBackdrop] = [lavenderSky, wisps, sunriseGlow, mountains, planet, dusk, warmRim]

  /// The backdrop for `date`'s day: `all[(day of year − 1) mod count]`.
  public static func pick(on date: Date, calendar: Calendar = .current) -> NewPageBackdrop {
    let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
    return all[(day - 1) % all.count]
  }
}
