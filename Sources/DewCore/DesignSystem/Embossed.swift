import SwiftUI

/// The applets' emboss, on the applet tiles and the selected pages' pills. On the tiles since 2026-09-30, after trying
/// an embossed rim. A 0.75 pt light just inside the edge from the bottom-right corner, up the right side and along the
/// top to the top-left corner (fading in and out at its ends), 1.2 pt around the top-right corner; and a very soft
/// shadow outside the shape only, shifted down and a little right (none on the top edge; clipped to the outside so it
/// doesn't show through a translucent fill). The shadow reaches `EmbossedEdges.shadowReach` beyond the shape's right
/// and bottom edges. Off, the content is left alone (same identity, so turning it on or off doesn't restart the
/// content's animations).
///
/// In a light sidebar (the light theme, and Magic's light frames) the light is white at 55 % (it was 90 %, a near-white
/// line on a tinted pill): over the translucent pill a partly white line is the pill's own colour lifted toward white,
/// so it takes the tab's hue in every theme, over the solid frame and the glass alike, and costs nothing more to draw.
/// A light mixed from the tab's tint instead vanished on the light theme's pale pills, which carry as much tint as it
/// does.
public struct EmbossedEdges: ViewModifier {
  public var isOn = true
  public var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  @Environment(\.colorScheme) private var colorScheme

  public init(isOn: Bool = true, cornerRadius: CGFloat = Metrics.tabRowCornerRadius) {
    self.isOn = isOn
    self.cornerRadius = cornerRadius
  }

  /// How far the shadow shows beyond the shape (offset plus blur: under half a level is left 4 pt out): a container that
  /// clips leaves this much room.
  public static let shadowReach = EmbossMetrics.shadowReach

  /// The light's stops along the shape's top-left → bottom-right diagonal, placed from its size so every shape gets the
  /// light chosen for an applet tile (about 72 × 42 pt, where these are the tile's stops 0.09 / 0.75 / 0.9):
  /// fading in over the top edge's first 8.7 pt, brightest from the top-right corner, 85 % of it 61 % of the way down the
  /// right side, a quarter at the bottom-right corner. Fixed stops stretched with the shape: on a 247 × 36 pt page pill
  /// its right side got a third of a tile's light, and the top faded in over 23 pt.
  public static func lightStops(for size: CGSize, peak: Double) -> [Gradient.Stop] {
    let w = size.width, h = size.height, d = w * w + h * h
    // Where a point on the top edge (x from the left) / the right side (y from the top) falls along the diagonal.
    func onTop(_ x: CGFloat) -> CGFloat { x * w / d }
    func onRight(_ y: CGFloat) -> CGFloat { (w * w + y * h) / d }
    let places: [CGFloat] = w > 9 && h > 2 ? [onTop(8.7), onRight(0.9), onRight(0.61 * h)] : [0.09, 0.75, 0.9]
    return [
      .init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(peak * 0.85), location: places[0]),
      .init(color: .white.opacity(peak), location: places[1]), .init(color: .white.opacity(peak * 0.85), location: places[2]),
      .init(color: .white.opacity(peak * 0.25), location: 1),
    ]
  }

  public func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let peak = dark ? 0.2 : 0.55
    content
      .background {
        if isOn {
          // Light: 15 % stronger than the tiles' first 10 % (reviewing the selected pages).
          shape.fill(Color.black.opacity(dark ? 0.45 : 0.115))
            .blur(radius: 1.5)
            .offset(x: 0.75, y: 1.25)
            .maskedOutside(reach: 8) { shape.fill(Color.black) }
            .allowsHitTesting(false)
        }
      }
      .overlay {
        if isOn {
          GeometryReader { g in
            ZStack {
              // The light: along the top and down the right side, fading out inside the two corners it ends in. Drawn as
              // its own line with linear / radial shading (an angular-gradient mask rendered differently on screen than
              // off screen).
              EmbossLightPath(radius: cornerRadius, inset: 0.375)
                .stroke(LinearGradient(stops: Self.lightStops(for: g.size, peak: peak), startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
              // A touch thicker around the top-right corner.
              EmbossLightPath(radius: cornerRadius, inset: 0.6, cornerOnly: true)
                .stroke(RadialGradient(colors: [.white.opacity(peak), .white.opacity(0)], center: .topTrailing, startRadius: 4, endRadius: 12),
                        style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
          }
          .allowsHitTesting(false)
        }
      }
  }
}

public extension View {
  /// `EmbossedEdges` around a rounded rectangle filling the view (10 pt corners, the page rows'), while `isOn`.
  func embossed(_ isOn: Bool = true, cornerRadius: CGFloat = Metrics.tabRowCornerRadius) -> some View {
    modifier(EmbossedEdges(isOn: isOn, cornerRadius: cornerRadius))
  }
}

/// The inner light line (start at the bottom-right corner, stop at the top-left one): from the middle of the
/// bottom-right corner's curve, up the right side, around the top-right corner, along the top, to the middle of the
/// top-left corner's curve; `cornerOnly`: just the top-right corner's curve (the slight thickening).
private struct EmbossLightPath: Shape {
  var radius: CGFloat
  var inset: CGFloat
  var cornerOnly = false

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: inset, dy: inset)
    let cr = max(0, min(radius - inset, r.width / 2, r.height / 2))
    var p = Path()
    let topRight = CGPoint(x: r.maxX - cr, y: r.minY + cr)
    if cornerOnly {
      p.addArc(center: topRight, radius: cr, startAngle: .degrees(10), endAngle: .degrees(-100), clockwise: true)
      return p
    }
    p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(45), endAngle: .degrees(0), clockwise: true)
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cr))
    p.addArc(center: topRight, radius: cr, startAngle: .degrees(0), endAngle: .degrees(-90), clockwise: true)
    p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
    p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(-135), clockwise: true)
    return p
  }
}
