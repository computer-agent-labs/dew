import AppKit
import DewCore
import SwiftUI

/// New page / empty workspace background: today's dithered picture (`NewPageBackdrop`), its light look or its dark
/// partner by the theme (the Mac's appearance under Magic and System). It fills the card up to its top edge, under the toolbar
/// band, which leaves it showing (`PaneToolbarTint.overBackdrop`), so the top bar and the background are one piece. Feeds
/// its colours into `Palette` (magic theme) while visible.
struct NewPageBackgroundView: View {
  /// Under frosted glass (`NewPageFrost`): a Dew Agent chat's tab, where the picture's dots fought the words over them.
  var frosted = false
  @Environment(AppState.self) private var app
  /// What the frost's veil is drawn in (`NewPageFrost`), for the palette's frosted colour.
  @Environment(\.colorScheme) private var colorScheme
  /// Updated via `.NSCalendarDayChanged` and system wake (instead of polling every minute via `TimelineView(.everyMinute)`)
  /// so a New Page left open past midnight, sleep, DST, or timezone changes advances with zero idle timers or wakeups.
  @State private var day = Calendar.current.startOfDay(for: Date())

  var body: some View {
    let look = Self.look(app.palette, on: day)
    NewPageBackdropView(look: look)
      .modifier(NewPageFrost(isOn: frosted))
      .onAppear {
        refreshDay()
        report(Self.look(app.palette, on: day))
      }
      .onChange(of: look) { _, look in report(look) }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshDay() }
      .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in refreshDay() }
      .ignoresSafeArea()
      // Paired on the same view, and counted by kind: another background going away leaves this one's wallpaper on, and a
      // plain one on screen keeps the frame on the picture's raw colours.
      .onAppear { app.palette.backdropAppeared(frosted: frosted) }
      .onDisappear { app.palette.backdropDisappeared(frosted: frosted) }
      // A view reused for a page of the other kind, and the veil's appearance: reported again.
      .onChange(of: frosted) { _, frosted in
        app.palette.backdropChangedKind(frosted: frosted)
        report(Self.look(app.palette, on: day))
      }
      .onChange(of: colorScheme) { _, scheme in if frosted { app.palette.frostVeilDark = scheme == .dark } }
      .accessibilityIdentifier("content.newPageBackground")
      .e2eFrame("content.newPageBackground")
  }

  private func refreshDay() {
    guard NewPageLook.pinnedDate == nil else { return }
    let today = Calendar.current.startOfDay(for: Date())
    if day != today { day = today }
  }

  /// Its picture's colours to the palette, and for a frosted one the veil's appearance.
  private func report(_ look: NewPageBackdrop.Look) {
    if frosted { app.palette.frostVeilDark = colorScheme == .dark }
    app.palette.apply(wallpaper: look.wallpaperColors)
  }

  /// Today's look (its picture, else its gradient) in the window's appearance: the Light or Dark theme's, else the Mac's.
  @MainActor static func look(_ palette: Palette, on date: Date? = nil) -> NewPageBackdrop.Look { NewPageLook.look(palette, on: date) }

}

/// Frosted glass over the new page's picture, for a page of words on it (a Dew Agent chat's tab): the picture blurred to
/// its soft colours, so no dots sit behind the letters, under a veil toward the window's appearance, so the words keep
/// their contrast. It stays one piece with the top bar: the band is clear over it, and its ink (worked out from the
/// picture's top, `PaneToolbarTint`) still reads while the picture's light or dark matches the window's, as it does for
/// Light, Dark, System and Magic (a Custom picture of the other lightness may want the veil taken from the picture
/// instead). A layer blur over a still picture, not a live backdrop of what's behind the window.
struct NewPageFrost: ViewModifier {
  let isOn: Bool
  @Environment(\.colorScheme) private var colorScheme

  /// How far the blur spreads, and how much of the veil (black in dark, white in light) lies over the blurred picture:
  /// `NewPageBackdrop.Frost`'s, which the palette's frosted colour takes too.
  static let blurRadius = NewPageBackdrop.Frost.blurRadius
  static func veilOpacity(dark: Bool) -> Double { NewPageBackdrop.Frost.veilOpacity(dark: dark) }

  func body(content: Content) -> some View {
    if isOn {
      let dark = colorScheme == .dark
      content
        // Opaque: the edges keep the picture's colour instead of fading to clear.
        .blur(radius: Self.blurRadius, opaque: true)
        .overlay { (dark ? Color.black : Color.white).opacity(Self.veilOpacity(dark: dark)) }
        .clipped()
    } else {
      content
    }
  }
}

/// Draws a `NewPageBackdrop.Look` at any size: its dithered picture, filling the space (aspect fill, centred) and scaled
/// without smoothing so its dots stay crisp; else the CSS gradient, sampled densely so it mixes in sRGB like CSS.
struct NewPageBackdropView: View {
  let look: NewPageBackdrop.Look

  var body: some View {
    if let picture = look.picture {
      GeometryReader { geo in
        Image(decorative: picture.image, scale: 1)
          .resizable()
          .interpolation(.none)
          .aspectRatio(contentMode: .fill)
          .frame(width: geo.size.width, height: geo.size.height)
          .clipped()
      }
    } else {
      gradientCanvas
    }
  }

  private var gradientCanvas: some View {
    let gradient = Self.cachedGradient(look)
    return Canvas { context, size in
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

  @MainActor private static var gradientCache: [(look: NewPageBackdrop.Look, gradient: Gradient)] = []

  /// Cached 33-stop gradient for `look` (avoids re-sampling stops on every resize or body update).
  @MainActor static func cachedGradient(_ look: NewPageBackdrop.Look) -> Gradient {
    if let hit = gradientCache.first(where: { $0.look == look }) { return hit.gradient }
    let built = gradient(look)
    if gradientCache.count >= 8 { gradientCache.removeFirst() }
    gradientCache.append((look, built))
    return built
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
          .environment(\.maxGlassOverDesktop, true)   // the page card's glass shows the desktop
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
