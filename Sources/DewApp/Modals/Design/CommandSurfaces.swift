import AppKit
import DewCore
import SwiftUI

/// `NSVisualEffectView` with a blur-radius tweak: keeps only the backdrop's gaussian blur
/// (radius configurable) and, when `toned`, re-tints the tone layer to grey 0.5 @ 0.3 with a lighten blend.
private final class GlassEffectNSView: NSVisualEffectView {
  var toned = true
  var blurRadius: CGFloat = 30

  override func updateLayer() {
    super.updateLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard let activeLayer = layer?.sublayers?.first, activeLayer.name?.hasPrefix("kCUIVariant") == true else { return }
    for sublayer in activeLayer.sublayers ?? [] {
      switch sublayer.name {
      case "backdrop":
        for filter in sublayer.filters ?? [] {
          let object = filter as AnyObject
          if object.value(forKey: "name") as? String == "gaussianBlur" {
            object.setValue(blurRadius, forKey: "inputRadius")
          } else {
            sublayer.filters?.removeAll { ($0 as AnyObject).isEqual(object) }
          }
        }
      case "tone":
        guard toned else { activeLayer.sublayers?.removeAll { $0.name == "tone" }; continue }
        sublayer.compositingFilter = CIFilter(name: "lightenBlendMode")
        sublayer.backgroundColor = CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.3)
      default:
        activeLayer.sublayers?.removeAll { $0.name == sublayer.name }
      }
    }
  }
}

struct GlassEffect: NSViewRepresentable {
  var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
  var toned = true
  var blurRadius: CGFloat = 30

  #if DEW_MAX_GLASS
  // The max glass twin (MaxGlass.swift): our backdrop with the same blur and tone, unless the arm keeps Apple's.
  func makeNSView(context: Context) -> NSView {
    guard MaxGlass.drawsOwnMaterials else { return makeSystemView() }
    return MaxGlassMaterialView(material: .blurOnly(radius: blurRadius, toned: toned), behindWindow: blendingMode == .behindWindow)
  }

  func updateNSView(_ nsView: NSView, context: Context) {}
  #else
  func makeNSView(context: Context) -> NSVisualEffectView { makeSystemView() }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
  #endif

  private func makeSystemView() -> NSVisualEffectView {
    let view = GlassEffectNSView()
    view.toned = toned
    view.blurRadius = blurRadius
    view.material = .fullScreenUI
    view.blendingMode = blendingMode
    view.state = .active
    view.isEmphasized = false
    return view
  }
}

/// Old `GlassPanel`: glass blur + 3 % noise + background tint (luminosity for near-white/black backgrounds, else
/// hardLight 40 % + color 30 %).
struct GlassPanelSurface: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  var overrideBackground: Color?
  var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
  var toned = true
  var blurRadius: CGFloat?

  private var backgroundColor: Color { overrideBackground ?? CommandTheme(palette).background }

  private var luminosityOpacity: Double? {
    let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)!
    let hpluv = backgroundColor.hpluv(for: appearance)
    guard hpluv.pastelSaturation < 100, hpluv.lightness < 15 || hpluv.lightness > 90 else { return nil }
    return 0.6 + (0.8 - 0.6) * pow(abs((2 * hpluv.lightness / 100) - 1), 0.5)
  }

  var body: some View {
    ZStack {
      if blendingMode == .behindWindow {
        GlassEffect(blendingMode: .behindWindow, toned: toned, blurRadius: blurRadius ?? 30)
      } else {
        GlassEffect(blendingMode: .withinWindow, toned: toned, blurRadius: blurRadius ?? 10)
        DewImage.noise
          .resizable(resizingMode: .tile)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .opacity(0.03)
          .blendMode(.overlay)
      }
      if let luminosityOpacity {
        backgroundColor.opacity(luminosityOpacity).blendMode(.luminosity)
      } else {
        backgroundColor.opacity(0.4).blendMode(.hardLight)
        backgroundColor.opacity(0.3).blendMode(.color)
      }
    }
  }
}

/// `Surface(.modal)`: within-window glass, blur 30, background tint, saturation 1.3.
struct ModalGlassSurface: View {
  var body: some View {
    GlassPanelSurface(blendingMode: .withinWindow, toned: false, blurRadius: 30)
      .saturation(1.3)
  }
}

/// `DarkerView`.
struct DarkerSurface: View {
  var body: some View {
    ZStack {
      Color.black.opacity(0.08).blendMode(.luminosity)
      Color(hex: "D6D6D6")!.opacity(0.45).blendMode(.colorBurn)
    }
  }
}

/// `Surface(.hovered(tint:))`: highlighted row background.
struct HoveredSurface: View {
  @Environment(\.colorScheme) private var colorScheme
  var tint: Color?

  var body: some View {
    ZStack {
      if let tint {
        tint.monoChromeSafe.opacity(0.3).blendMode(.color)
      }
      if colorScheme == .dark {
        DarkerSurface()
      } else {
        Color(hex: "5E5E5E")!.opacity(0.17).blendMode(.colorDodge)
        if let tint, !tint.isBasicallyMonochrome(for: NSAppearance(named: .aqua)!) {
          tint.opacity(0.15)
        } else {
          Color.black.opacity(0.1).blendMode(.luminosity)
        }
      }
    }
  }
}
