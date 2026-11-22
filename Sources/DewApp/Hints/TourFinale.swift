import DewCore
import SwiftUI

// The walkthrough's last card, its payoff (the shimmer always neutral, never the accent, and no pulse or press on the
// card). The card comes in as every card does. Gone with "Start browsing", the intro's band of light crosses the window
// (`TourFinaleSweep`), drawn in the main window over the page and taking no clicks. Reduce Motion or animations off:
// none.

/// The intro's band of light after Get started (`IntroTiming.band`, crossing the sign-in card): a soft band, tilted
/// 20°, across the whole window from left to right in 0.8 s, at an even pace. Always neutral, never the accent (the
/// 2026-11-22): white, added as light on a dark window as on the card, and laid over a light one, where added
/// light would show nothing.
struct TourFinaleSweep: View {
  @Environment(\.colorScheme) private var colorScheme
  @State private var at: CGFloat = 0

  var body: some View {
    let dark = colorScheme == .dark
    let colour = Color.white.opacity(dark ? 0.12 : 0.45)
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
