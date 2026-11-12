import AppKit
import DewCore

/// The command modals' surfaces (Modals/Design/CommandSurfaces.swift, as Core Animation layers with the same blend
/// modes: SwiftUI's `blendMode` is a compositing filter on a layer here).
@MainActor
enum TwinCommandSurfaces {
  private static func fill(_ color: NSColor, _ alpha: CGFloat, blend: String?, appearance: NSAppearance) -> CALayer {
    let layer = CALayer()
    layer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer.backgroundColor = color.opacity(alpha).cgColor(in: appearance)
    if let blend { layer.compositingFilter = blend }
    return layer
  }

  /// `DarkerSurface`: black 8 % in luminosity, then #D6D6D6 at 45 % in colour burn.
  static func darker(appearance: NSAppearance) -> [CALayer] {
    [fill(.black, 0.08, blend: "luminosityBlendMode", appearance: appearance),
     fill(NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 1), 0.45, blend: "colorBurnBlendMode", appearance: appearance)]
  }

  /// `HoveredSurface(tint:)`: a highlighted row's ground.
  static func hovered(tint: NSColor?, appearance: NSAppearance) -> [CALayer] {
    var layers: [CALayer] = []
    if let tint { layers.append(fill(tint.monoChromeSafe, 0.3, blend: "colorBlendMode", appearance: appearance)) }
    if ColorMath.isDark(appearance) {
      layers += darker(appearance: appearance)
    } else {
      layers.append(fill(NSColor(srgbRed: 0x5E / 255, green: 0x5E / 255, blue: 0x5E / 255, alpha: 1), 0.17, blend: "colorDodgeBlendMode",
                         appearance: appearance))
      if let tint, !tint.isBasicallyMonochrome(for: NSAppearance(named: .aqua)!) {
        layers.append(fill(tint, 0.15, blend: nil, appearance: appearance))
      } else {
        layers.append(fill(.black, 0.1, blend: "luminosityBlendMode", appearance: appearance))
      }
    }
    return layers
  }

  /// `ModalBackdrop` without the blur: grey (0.6 light, 0.4 dark) at 30 % in luminosity, then `DarkerSurface`.
  static func backdropTone(appearance: NSAppearance) -> [CALayer] {
    let grey = NSColor(white: ColorMath.isDark(appearance) ? 0.4 : 0.6, alpha: 1)
    return [fill(grey, 0.3, blend: "luminosityBlendMode", appearance: appearance)] + darker(appearance: appearance)
  }
}

/// A layer that holds surface layers and keeps them at its bounds.
final class TwinSurfaceLayer: CALayer {
  override init() {
    super.init()
    actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
  }

  override init(layer: Any) { super.init(layer: layer) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func show(_ layers: [CALayer]) {
    sublayers = layers
    setNeedsLayout()
  }

  override func layoutSublayers() {
    super.layoutSublayers()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in sublayers ?? [] { layer.frame = bounds }
    CATransaction.commit()
  }
}
