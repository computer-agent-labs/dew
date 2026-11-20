import DewCore
import SwiftUI

// The walkthrough's last card, its payoff. Once the card is in, it's pressed in and springs back as Lazy Search's bar
// does when Tab takes it into a mode (`LazySearchView.bounceIntoMode`, `HintPresenter.pressFinale`), with that bar's
// halo spreading round it and fading (`TourFinaleHalo`). Gone with "Start browsing", the intro's band of light crosses
// the window (`TourFinaleSweep`). Both are drawn in the main window, under the card's panel (`HintSpotlightLayer`), and
// take no clicks. Reduce Motion or animations off: the card as it is.

/// The halo, as Lazy Search's when Tab takes it into a site's search (`SiteSearchHalo`): the card's own shape in Dew's
/// accent, spreading from its edge out to about 40 pt and softening as it goes, in quickly and then out, over 1.1 s;
/// only past the card's edge, never on it. No ring: a soft glow with no line.
struct TourFinaleHalo: View {
  /// When the press comes, after the card has started in (ms), and how far in it goes (Lazy Search's 1.5 %).
  static let pressAfter = 380
  static let pressScale: CGFloat = 0.985
  /// How long the halo takes to spread out and fade (s).
  static let spread = 1.1

  let card: CGRect
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var progress: CGFloat = 0

  var body: some View {
    let shape = HintCardShape(side: nil, tip: nil)
    Color.clear
      .frame(width: card.width, height: card.height)
      .background {
        shape.fill(palette.accent)
          .modifier(TourFinaleHaloSpread(progress: progress, peak: colorScheme == .dark ? 0.45 : 0.32))
          // Cut out the card's own shape: the halo only shows past its edge.
          .mask {
            Rectangle()
              .padding(-120)
              .overlay { shape.blendMode(.destinationOut) }
              .compositingGroup()
          }
      }
      .offset(x: card.minX, y: card.minY)
      .opacity(reduceMotion ? 0 : 1)
      .onAppear {
        guard !reduceMotion else { return }
        // motion: Lazy Search's halo (`SiteSearchHalo`), round the last card as it's pressed
        withAnimation(Motion.scaled(.timingCurve(0.2, 0.55, 0.35, 1, duration: Self.spread))) { progress = 1 }
      }
  }
}

/// The halo's spread, softness and fade from its progress (`SiteSearchHaloSpread`'s): worked out on every frame, since an
/// opacity that rises and falls can't be interpolated between its two ends, both zero.
nonisolated private struct TourFinaleHaloSpread: ViewModifier, Animatable {
  var progress: CGFloat
  let peak: Double

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let p = Double(progress)
    content
      .padding(-(2 + 38 * progress))
      .blur(radius: 6 + 18 * progress)
      .opacity(peak * min(1, p * 5) * (1 - p))
  }
}

/// The intro's band of light after Get started (`IntroTiming.band`, crossing the sign-in card): a soft band, tilted
/// 20°, across the whole window from left to right in 0.8 s, at an even pace. White and added as light in dark, as on
/// the card; on a light window white adds nothing, so there it's the sunrise's gold.
struct TourFinaleSweep: View {
  @Environment(\.colorScheme) private var colorScheme
  @State private var at: CGFloat = 0

  var body: some View {
    let dark = colorScheme == .dark
    let colour = dark ? Color.white.opacity(0.12) : Color(red: 1, green: 0.78, blue: 0.5).opacity(0.22)
    GeometryReader { proxy in
      let width = max(188, proxy.size.width * 0.2)
      LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: colour, location: 0.5), .init(color: .clear, location: 1)],
                     startPoint: .leading, endPoint: .trailing)
        .frame(width: width, height: proxy.size.height * 2)
        .rotationEffect(.degrees(20))
        .offset(x: -width * 2 + (proxy.size.width + width * 4) * at, y: -proxy.size.height / 2)
        .blendMode(dark ? .plusLighter : .normal)
    }
    .onAppear {
      // motion: the intro's band of light after Get started, now across the window as the walkthrough ends
      withAnimation(Motion.scaled(.linear(duration: 0.8))) { at = 1 }
    }
  }
}
