import DewCore
import SwiftUI

/// New page / empty workspace background: today's soft gradient (`NewPageBackdrop`), its light look or its dark partner
/// by the theme (the Mac's appearance under Magic and System). It fills the card up to its top edge, under the toolbar
/// band, which leaves it showing (`PaneToolbarTint.overBackdrop`), so the top bar and the gradient are one piece. Feeds
/// its colours into `Palette` (magic theme) while visible.
struct NewPageBackgroundView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    // Checked every minute, so a background left on screen past midnight moves on to the next day's gradient.
    TimelineView(.everyMinute) { timeline in
      let look = Self.look(app.palette, on: timeline.date)
      NewPageBackdropView(look: look)
        .onAppear {
          app.palette.apply(wallpaper: look.wallpaperColors)
          app.palette.showsWallpaper = true
        }
        .onChange(of: look) { _, look in app.palette.apply(wallpaper: look.wallpaperColors) }
    }
    .ignoresSafeArea()
    .onDisappear { app.palette.showsWallpaper = false }
    .accessibilityIdentifier("content.newPageBackground")
    .e2eFrame("content.newPageBackground")
  }

  /// Today's gradient in the window's appearance: the Light or Dark theme's, else the Mac's.
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look {
    let dark = switch palette.setting {
    case .light: false
    case .dark: true
    case .system, .magic: palette.systemIsDark
    case .custom: palette.customTheme.appearance.isDark(systemIsDark: palette.systemIsDark)
    }
    // The Custom theme's new page is its own colours, softer (`CustomTheme.newPageColors`), as Dia's new tab takes the
    // profile's colour.
    if palette.setting == .custom { return palette.customTheme.newPageLook(dark: dark) }
    return NewPageBackdrop.pick(on: date ?? Date()).look(dark: dark)
  }
}

/// Draws a `NewPageBackdrop.Look` at any size: the CSS gradient, sampled densely so it mixes in sRGB like CSS.
struct NewPageBackdropView: View {
  let look: NewPageBackdrop.Look

  var body: some View {
    let gradient = Self.gradient(look)
    Canvas { context, size in
      switch look.shape {
      case .linear(let degrees):
        let (ray, length) = NewPageBackdrop.Look.ray(degrees: degrees, in: size)
        let half = CGVector(dx: ray.dx * length / 2, dy: ray.dy * length / 2)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(gradient, startPoint: CGPoint(x: center.x - half.dx, y: center.y - half.dy),
                                           endPoint: CGPoint(x: center.x + half.dx, y: center.y + half.dy)))
      case let .radial(center, radii):
        let rx = radii.width * size.width, ry = radii.height * size.height
        guard rx > 0, ry > 0 else { return }
        // A circle of radius rx squashed to the ellipse; the rect covers the view in the squashed coordinates.
        var squashed = context
        squashed.translateBy(x: center.x * size.width, y: center.y * size.height)
        squashed.scaleBy(x: 1, y: ry / rx)
        let cover = CGRect(x: -center.x * size.width, y: -center.y * size.height * rx / ry, width: size.width, height: size.height * rx / ry)
        squashed.fill(Path(cover), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: rx))
      }
    }
  }

  /// 33 samples of the gradient over its ray; past the end the last colour carries on.
  static func gradient(_ look: NewPageBackdrop.Look) -> Gradient {
    let count = 33
    return Gradient(stops: (0..<count).map {
      let t = Double($0) / Double(count - 1)
      return .init(color: Color(rgba: look.color(at: t)), location: t)
    })
  }
}

/// A new page (or an empty workspace) in incognito, "Quiet" (pick, 2026-10-12;
/// new page B): plain ink with a faint hat and glasses and one line, under Lazy Search, which opens with it (⇧W's
/// command, New Page). Nothing is loaded for it: no wallpaper, and the palette takes no colours from one. From macOS 26
/// the ink is glass, filled like the incognito frame (2026-10-29).
struct IncognitoNewPageView: View {
  static let text = "Nothing here is saved. Websites and your network can still see what you visit."

  var body: some View {
    ZStack {
      if LiquidGlass.isAvailable {
        FrameGlass(fill: InkGlass.newPage, shape: Rectangle(), fillOpacity: InkGlass.glassFillOpacity)
          #if DEW_MAX_GLASS
          .environment(\.maxGlassOverDesktop, true)   // the page card's glass shows the desktop
          #endif
      } else {
        InkGlass.newPage
      }
      // The mockup's 200 pt symbol at 7 %, a little above the middle (the 24-point grid's −62 %).
      DewImage.symbol(.incognito)
        .font(.system(size: 194))
        .foregroundStyle(InkGlass.text.opacity(0.07))
        .offset(y: -24)
        .accessibilityHidden(true)
      Text(Self.text)
        .font(.system(size: 12.5))
        .foregroundStyle(InkGlass.mutedText)
        .multilineTextAlignment(.center)
        .lineSpacing(3)
        .frame(maxWidth: 380)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 70)
    }
    .clipped()
    .accessibilityIdentifier("content.incognitoNewPage")
  }
}
