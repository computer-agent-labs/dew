import AppKit
import DewCore
import QuartzCore

/// The emboss on applet tiles and the selected pages' pills (Embossed.swift's `EmbossedEdges`, on Core Animation): a very
/// soft shadow outside the shape only (black 11.5 % light / 45 % dark, blur 1.5, 0.75 right and 1.25 down, cut out by
/// the shape), and a thin light inside the edge from the bottom-right corner up the right side and along the top to the
/// top-left corner (0.75 pt, white at 55 % light / 20 % dark at its peak, the same stops along the diagonal), 1.2 pt
/// around the top-right corner. Layers of their own, added under and over a pill.
@MainActor
final class TwinEmboss {
  let shadow = TwinStillLayer()
  let light = TwinStillLayer()
  private let shadowShape = TwinStillShapeLayer()
  private let shadowMask = TwinStillShapeLayer()
  private let lineGradient = TwinStillGradientLayer()
  private let lineMask = TwinStillShapeLayer()
  private let cornerGradient = TwinStillGradientLayer()
  private let cornerMask = TwinStillShapeLayer()

  init() {
    for layer in [shadow, light, shadowShape, shadowMask, lineGradient, lineMask, cornerGradient, cornerMask] {
      layer.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(), "colors": NSNull(), "locations": NSNull(),
                       "hidden": NSNull(), "opacity": NSNull(), "fillColor": NSNull()]
    }
    shadow.addSublayer(shadowShape)
    shadowMask.fillRule = .evenOdd
    shadow.mask = shadowMask
    lineMask.fillColor = nil
    lineMask.lineWidth = 0.75
    lineMask.lineCap = .round
    lineMask.strokeColor = NSColor.black.cgColor
    lineGradient.mask = lineMask
    lineGradient.startPoint = CGPoint(x: 0, y: 0)
    lineGradient.endPoint = CGPoint(x: 1, y: 1)
    cornerMask.fillColor = nil
    cornerMask.lineWidth = 1.2
    cornerMask.lineCap = .round
    cornerMask.strokeColor = NSColor.black.cgColor
    cornerGradient.mask = cornerMask
    cornerGradient.type = .radial
    light.addSublayer(lineGradient)
    light.addSublayer(cornerGradient)
  }

  /// Lays it on `rect` (in the layers' superlayer coordinates, top-down), with `cornerRadius`, in `dark` or light.
  func update(rect: CGRect, cornerRadius: CGFloat, dark: Bool, isOn: Bool) {
    shadow.isHidden = !isOn
    light.isHidden = !isOn
    guard isOn else { return }
    let reach: CGFloat = 8
    shadow.frame = rect.insetBy(dx: -reach, dy: -reach)
    let local = CGRect(x: reach, y: reach, width: rect.width, height: rect.height)
    // The shadow: the shape, offset, blurred (a layer shadow of a transparent shape with the same blur), outside only.
    shadowShape.frame = shadow.bounds
    shadowShape.path = TwinShapes.continuous(local.offsetBy(dx: 0.75, dy: 1.25), radius: cornerRadius)
    shadowShape.fillColor = NSColor.black.withAlphaComponent(dark ? 0.45 : 0.115).cgColor
    shadowShape.filters = [Self.blur(1.5)].compactMap { $0 }
    let outside = CGMutablePath()
    outside.addRect(shadow.bounds)
    outside.addPath(TwinShapes.continuous(local, radius: cornerRadius))
    shadowMask.frame = shadow.bounds
    shadowMask.path = outside
    // The light.
    light.frame = rect
    let size = rect.size
    let peak = dark ? 0.2 : 0.55
    lineGradient.frame = light.bounds
    lineMask.frame = light.bounds
    lineMask.path = Self.lightPath(in: light.bounds, radius: cornerRadius, inset: 0.375, cornerOnly: false)
    let stops = Self.lightStops(for: size, peak: peak)
    lineGradient.colors = stops.map { NSColor.white.withAlphaComponent($0.opacity).cgColor }
    lineGradient.locations = stops.map { NSNumber(value: Double($0.location)) }
    cornerGradient.frame = light.bounds
    cornerMask.frame = light.bounds
    cornerMask.path = Self.lightPath(in: light.bounds, radius: cornerRadius, inset: 0.6, cornerOnly: true)
    cornerGradient.colors = [NSColor.white.withAlphaComponent(peak).cgColor, NSColor.white.withAlphaComponent(peak).cgColor,
                             NSColor.white.withAlphaComponent(0).cgColor]
    // SwiftUI's RadialGradient(startRadius: 4, endRadius: 12) at the top-right corner.
    let diagonal = max(1, max(size.width, size.height))
    cornerGradient.locations = [0, NSNumber(value: Double(4 / 12)), 1]
    cornerGradient.startPoint = CGPoint(x: 1, y: 0)
    cornerGradient.endPoint = CGPoint(x: 1 + 12 / size.width, y: 12 / size.height)
    _ = diagonal
  }

  private static func blur(_ radius: CGFloat) -> CIFilter? {
    let filter = CIFilter(name: "CIGaussianBlur")
    filter?.setValue(radius, forKey: kCIInputRadiusKey)
    return filter
  }

  /// `EmbossedEdges.lightStops`: the light's stops along the top-left → bottom-right diagonal, placed from the size.
  static func lightStops(for size: CGSize, peak: Double) -> [(opacity: Double, location: CGFloat)] {
    let w = size.width, h = size.height, d = w * w + h * h
    func onTop(_ x: CGFloat) -> CGFloat { x * w / d }
    func onRight(_ y: CGFloat) -> CGFloat { (w * w + y * h) / d }
    let places: [CGFloat] = w > 9 && h > 2 ? [onTop(8.7), onRight(0.9), onRight(0.61 * h)] : [0.09, 0.75, 0.9]
    return [(0, 0), (peak * 0.85, places[0]), (peak, places[1]), (peak * 0.85, places[2]), (peak * 0.25, 1)]
  }

  /// `EmbossLightPath`: from the middle of the bottom-right corner's curve, up the right side, around the top-right
  /// corner, along the top, to the middle of the top-left corner's curve (top-down coordinates).
  static func lightPath(in rect: CGRect, radius: CGFloat, inset: CGFloat, cornerOnly: Bool) -> CGPath {
    let r = rect.insetBy(dx: inset, dy: inset)
    let cr = max(0, min(radius - inset, r.width / 2, r.height / 2))
    let p = CGMutablePath()
    let topRight = CGPoint(x: r.maxX - cr, y: r.minY + cr)
    func rad(_ degrees: CGFloat) -> CGFloat { degrees * .pi / 180 }
    if cornerOnly {
      p.addArc(center: topRight, radius: cr, startAngle: rad(10), endAngle: rad(-100), clockwise: true)
      return p
    }
    p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: rad(45), endAngle: 0, clockwise: true)
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cr))
    p.addArc(center: topRight, radius: cr, startAngle: 0, endAngle: rad(-90), clockwise: true)
    p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
    p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: rad(-90), endAngle: rad(-135), clockwise: true)
    return p
  }
}
