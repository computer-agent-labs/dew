import DewCore
import SwiftUI

/// Browse in peace's page in the preview: a made-up recipe blog, drawn, with a loud spam banner between its title and
/// its text. Nothing is loaded and nothing on it is real.
///
/// What shows is `SetupAdDemo`'s: the step starts with the blocker off (`OnboardingSystem.adBlockerStartsOff`), so the ad
/// stays until the person turns it on and it pops; Off brings it back (it inflates and pushes the text down); On pops it
/// again; a later visit after a pop starts clean. With the blocker on already (a resumed setup), it rests, then pops. Each pop
/// ends with a short "Ad blocked" note where the ad was. With Reduce Motion or animations off it fades, no burst.
struct PreviewAdPage: View {
  let theme: PreviewTheme
  /// The ad blocker is on (`SetupPreviewSpec.adBlocked`).
  let blocked: Bool

  static let pageTitle = "Pastéis de nata at home"
  /// How long the page shows the ad before an ad blocker that's on pops it, and how long the note stays: rests, not
  /// motions, so they keep their lengths.
  static let restBeforePop: Duration = .milliseconds(1000)
  static let noteStays: Duration = .milliseconds(1600)
  /// The text's settling after the pop, before the note shows (it would move with the text otherwise).
  static let settle = 0.3
  /// The burst's parts, as designed (each played through `Motion.duration`): it blows up like a balloon, pops, and its
  /// bits fly.
  static let inflate = 0.8, pop = 0.06, spray = 0.42

  /// This setup's first pop has played: a later visit shows the clean page (reset by each new setup).
  @MainActor static var popped = false

  @State private var demo = SetupAdDemo()
  @State private var bursts = 0
  /// Bumped when the switch goes off: the ad and its bits start over from rest, so a pop under way stops (its
  /// keyframes would play on to nothing otherwise).
  @State private var resets = 0
  @State private var showsNote = false
  /// The burst plays: animations on and Reduce Motion off (`Motion.duration` alone keeps a length with them).
  private var bursting: Bool { Motion.animationsAllowed && !Motion.reduceMotion }

  var body: some View {
    ZStack(alignment: .topLeading) {
      article
      // The spray stays where the ad was while the text moves up under it; the note after it.
      PreviewAdSpray(trigger: bursts)
        .id(resets)
        .frame(width: PreviewAdBanner.size.width, height: PreviewAdBanner.size.height)
        .offset(x: Self.margin, y: Self.adTop)
      // On the byline's line, at the page's right edge: clear of the text and the picture.
      note
        .frame(width: PreviewAdBanner.size.width, alignment: .trailing)
        // Centred on the byline.
        .offset(x: Self.margin, y: Self.adTop - 58)
    }
    .allowsHitTesting(false)
    .clipped()
    .onAppear {
      demo = SetupAdDemo(played: Self.popped)
      demo.enter(blocked: blocked)
      if demo.phase == .resting { rest() }
    }
    .onDisappear { demo.leave() }
    .onChange(of: blocked) { _, on in
      demo.switched(on: on)
      showsNote = false
      if !on { resets += 1 }
      if demo.phase == .bursting { burst() }
    }
    // Back, it inflates and pushes the text down; gone, the text closes up (a fade and no spring with Reduce Motion).
    .animationWrapper(bursting ? .spring(response: 0.35, dampingFraction: 0.7) : .easeOut(duration: 0.2), value: demo.showsAd)
  }

  private static let margin: CGFloat = 28
  /// The ad's top in the page: under the site's name, the title and the byline.
  private static let adTop: CGFloat = 176

  private var article: some View {
    VStack(alignment: .leading, spacing: 0) {
      // The site's bar: its name and a few links.
      HStack(spacing: 8) {
        Circle().fill(Color(red: 0.93, green: 0.66, blue: 0.24)).frame(width: 14, height: 14)
        Text(verbatim: "Crumb & Custard").font(.system(size: 15, weight: .bold, design: .serif)).foregroundStyle(theme.text)
        Spacer()
        ForEach(["Recipes", "Travel", "About"], id: \.self) { link in
          Text(verbatim: link).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.muted)
        }
      }
      .frame(height: 52)
      Rectangle().fill(theme.text.opacity(0.08)).frame(height: 1)
      Text(verbatim: Self.pageTitle)
        .font(.system(size: 31, weight: .bold, design: .serif))
        .foregroundStyle(theme.text)
        .padding(.top, 26)
      Text(verbatim: "By Inês Duarte · 6 min read")
        .font(.system(size: 12.5)).foregroundStyle(theme.muted)
        .padding(.top, 8)
        .padding(.bottom, 20)
      if demo.showsAd {
        PreviewAdBanner(bursts: bursts)
          .id(resets)
          .padding(.bottom, 22)
          // Popped, it's already invisible when it leaves; faded, it fades.
          .transition(.asymmetric(insertion: bursting ? .scale(scale: 0.6).combined(with: .opacity) : .opacity,
                                  removal: bursting ? .identity : .opacity))
          .e2eFrame("setup.adDemo.ad")
      }
      hero
      paragraph(Self.copy[0]).padding(.top, 20)
      paragraph(Self.copy[1]).padding(.top, 12)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Self.margin)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// "Ad blocked", for a moment, where the ad was.
  private var note: some View {
    HStack(spacing: 6) {
      Image(systemName: "checkmark.shield.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.green)
      Text(verbatim: "Ad blocked").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background {
      Capsule().fill(theme.dark ? Color(white: 0.22) : .white)
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }
    .opacity(showsNote ? 1 : 0)
    .scaleEffect(showsNote ? 1 : 0.9)
    .animationWrapper(.easeOut(duration: 0.2), value: showsNote)
    .e2eFrame("setup.adDemo.note")
  }

  /// The recipe's picture: three tarts on a warm board.
  private var hero: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return shape
      .fill(LinearGradient(colors: [Color(red: 0.96, green: 0.86, blue: 0.7), Color(red: 0.87, green: 0.66, blue: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing))
      .overlay {
        HStack(spacing: 26) {
          ForEach(0..<3, id: \.self) { index in PreviewTart(seed: index) }
        }
      }
      .frame(height: 176)
  }

  /// The post's first paragraphs (a real-looking page, not grey bars).
  static let copy = [
    "Crisp, flaky pastry and a just-set custard, scorched in spots: the tart every Lisbon café sells by the dozen. "
      + "You need a very hot oven, a little patience, and a muffin tin.",
    "Start with the pastry. Roll it thin, brush it with soft butter, then roll it up tight into a log and chill it for "
      + "an hour, so the layers stay crisp.",
  ]

  private func paragraph(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.system(size: 15, design: .serif))
      .foregroundStyle(theme.text.opacity(0.78))
      .lineSpacing(4)
      .fixedSize(horizontal: false, vertical: true)
  }

  /// The first visit's rest, then the pop.
  private func rest() {
    let generation = demo.generation
    Task { @MainActor in
      // motion: a rest, not a move (the ad on the page for a moment before it pops)
      try? await Task.sleep(for: Self.restBeforePop)
      // A switch during the rest made it stale: that switch already did what was needed.
      guard demo.generation == generation else { return }
      demo.restEnded(generation)
      if demo.phase == .bursting { burst() }
    }
  }

  /// The pop: it blows up and bursts, then it's gone, the text closing up, and the note for a moment.
  private func burst() {
    Self.popped = true
    let generation = demo.generation
    if bursting { bursts += 1 }
    Task { @MainActor in
      if bursting { try? await Task.sleep(for: .seconds(Motion.duration(Self.inflate + Self.pop))) }
      demo.burstEnded(generation)
      guard demo.phase == .blocked, demo.generation == generation else { return }
      try? await Task.sleep(for: .seconds(Motion.duration(Self.settle)))
      guard demo.generation == generation else { return }
      showsNote = true
      // motion: a rest, not a move (how long the note stays)
      try? await Task.sleep(for: Self.noteStays)
      if demo.generation == generation { showsNote = false }
    }
  }
}

/// The spam: a yellow and red banner, as loud as the worst of them. Cheeky, no anatomy, and it says it's fake. Each
/// burst blows it up like a balloon: it swells (faster as it fills), its corners round out, a shine comes up and it
/// strains, then it's gone at the pop (`PreviewAdSpray` draws the bits).
struct PreviewAdBanner: View {
  /// Each change plays one burst (`PreviewAdPage`).
  let bursts: Int

  static let size = CGSize(width: 556 - 2 * 28, height: 150)
  private static let red = Color(red: 0.86, green: 0.1, blue: 0.12)

  var body: some View {
    KeyframeAnimator(initialValue: PreviewAdBalloon(), trigger: bursts) { balloon in
      banner(balloon)
        .scaleEffect(x: balloon.scaleX, y: balloon.scaleY)
        .rotationEffect(.degrees(balloon.tilt))
        .opacity(balloon.opacity)
    } keyframes: { _ in
      let inflate = PreviewAdPage.inflate, pop = PreviewAdPage.pop
      // Wider and taller in turn, as a balloon fills, faster toward the end.
      KeyframeTrack(\.scaleX) {
        CubicKeyframe(1.08, duration: Motion.duration(inflate * 0.25))
        CubicKeyframe(1.05, duration: Motion.duration(inflate * 0.15))
        CubicKeyframe(1.11, duration: Motion.duration(inflate * 0.25))
        // Kept inside the page's column (the page clips past 1.16).
        CubicKeyframe(1.16, duration: Motion.duration(inflate * 0.35))
        LinearKeyframe(1.2, duration: Motion.duration(pop))
        LinearKeyframe(1.2, duration: Motion.duration(0.2))
      }
      KeyframeTrack(\.scaleY) {
        CubicKeyframe(1.05, duration: Motion.duration(inflate * 0.25))
        CubicKeyframe(1.11, duration: Motion.duration(inflate * 0.15))
        CubicKeyframe(1.14, duration: Motion.duration(inflate * 0.25))
        CubicKeyframe(1.3, duration: Motion.duration(inflate * 0.35))
        LinearKeyframe(1.42, duration: Motion.duration(pop))
        LinearKeyframe(1.42, duration: Motion.duration(0.2))
      }
      KeyframeTrack(\.round) {
        CubicKeyframe(1, duration: Motion.duration(inflate))
      }
      KeyframeTrack(\.shine) {
        LinearKeyframe(0, duration: Motion.duration(inflate * 0.2))
        CubicKeyframe(1, duration: Motion.duration(inflate * 0.8))
      }
      // It strains just before it goes.
      KeyframeTrack(\.tilt) {
        LinearKeyframe(0, duration: Motion.duration(inflate * 0.6))
        CubicKeyframe(-1.6, duration: Motion.duration(inflate * 0.1))
        CubicKeyframe(1.6, duration: Motion.duration(inflate * 0.1))
        CubicKeyframe(-1.2, duration: Motion.duration(inflate * 0.1))
        CubicKeyframe(0.6, duration: Motion.duration(inflate * 0.1))
      }
      KeyframeTrack(\.opacity) {
        LinearKeyframe(1, duration: Motion.duration(inflate))
        LinearKeyframe(0, duration: Motion.duration(pop))
        LinearKeyframe(0, duration: Motion.duration(0.2))
      }
    }
  }

  private func banner(_ balloon: PreviewAdBalloon) -> some View {
    // Its corners round out as it fills, toward a balloon's ends.
    let shape = RoundedRectangle(cornerRadius: 10 + 62 * balloon.round, style: .continuous)
    return HStack(spacing: 16) {
      Text(verbatim: "🍆").font(.system(size: 62)).rotationEffect(.degrees(-14))
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: "MIRACLE ENLARGEMENT").font(.system(size: 21, weight: .black)).foregroundStyle(Self.red)
        Text(verbatim: "Doctors HATE this one weird trick").font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.black.opacity(0.8))
        Text(verbatim: "+3 inches in 7 days!*").font(.system(size: 16, weight: .heavy)).foregroundStyle(.black)
          .padding(.top, 2)
        HStack(spacing: 10) {
          Text(verbatim: "CLAIM NOW »").font(.system(size: 12.5, weight: .black)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(Self.red))
          Text(verbatim: "*of screen. This ad is fake.").font(.system(size: 9.5)).foregroundStyle(.black.opacity(0.55))
        }
        .padding(.top, 5)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 18)
    .frame(width: Self.size.width, height: Self.size.height)
    .background {
      shape.fill(LinearGradient(colors: [Color(red: 1, green: 0.93, blue: 0.2), Color(red: 1, green: 0.8, blue: 0.1)],
                                startPoint: .top, endPoint: .bottom))
    }
    // The stretched rubber's shine, top left.
    .overlay(alignment: .topLeading) {
      Ellipse()
        .fill(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
        .frame(width: 150, height: 34)
        .rotationEffect(.degrees(-8))
        .offset(x: 34, y: 10)
        .opacity(balloon.shine * 0.7)
        .allowsHitTesting(false)
    }
    .clipShape(shape)
    .overlay { shape.strokeBorder(Self.red, style: StrokeStyle(lineWidth: 3, dash: [9, 5])) }
    .overlay(alignment: .topTrailing) {
      Text(verbatim: "AD").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black.opacity(0.5))
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.7)))
        .padding(6 + 20 * balloon.round)
        .opacity(1 - balloon.round)
    }
  }
}

private struct PreviewAdBalloon {
  var scaleX = 1.0
  var scaleY = 1.0
  var round = 0.0
  var shine = 0.0
  var tilt = 0.0
  var opacity = 1.0
}

/// What's left of the ad as it pops: a thin ring swelling out and drops in its colours flying off, fading. Ten drops in
/// fixed directions (no randomness), drawn only while a burst plays.
struct PreviewAdSpray: View {
  let trigger: Int

  private struct Drop {
    let angle: Double, distance: CGFloat, size: CGFloat, color: Color
  }

  /// The popped balloon's half size: where the drops start.
  private static let edge = CGSize(width: PreviewAdBanner.size.width * 1.16 / 2, height: PreviewAdBanner.size.height * 1.3 / 2)

  private static let drops: [Drop] = {
    let colors = [Color(red: 1, green: 0.86, blue: 0.15), Color(red: 0.86, green: 0.1, blue: 0.12), .white,
                  Color(red: 1, green: 0.75, blue: 0.1), Color(red: 0.55, green: 0.3, blue: 0.75)]
    return (0..<16).map { index in
      Drop(angle: Double(index) * 22.5 + (index.isMultiple(of: 2) ? 7 : -5), distance: index.isMultiple(of: 3) ? 90 : 60,
           size: index.isMultiple(of: 2) ? 20 : 14, color: colors[index % colors.count])
    }
  }()

  var body: some View {
    // At rest: the spray's end, nothing drawn.
    Color.clear.keyframeAnimator(initialValue: PreviewAdSprayState(), trigger: trigger) { content, state in
      content.overlay {
        if state.visible > 0 {
          ZStack {
            Ellipse()
              .strokeBorder(Color.white.opacity(0.9), lineWidth: 3)
              .frame(width: PreviewAdBanner.size.width, height: PreviewAdBanner.size.height)
              .scaleEffect(1.3 + 0.9 * state.spread)
              .opacity(state.visible * (1 - state.spread))
            ForEach(Array(Self.drops.enumerated()), id: \.offset) { _, drop in
              let radians = drop.angle * .pi / 180
              Circle().fill(drop.color)
                .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                .frame(width: drop.size, height: drop.size)
                .scaleEffect(1 - 0.5 * state.spread)
                // From the popped balloon's outline, outward.
                .offset(x: cos(radians) * (Self.edge.width + drop.distance * 1.4 * state.spread),
                        y: sin(radians) * (Self.edge.height + drop.distance * state.spread))
                .opacity(state.visible * (1 - state.spread * state.spread))
            }
          }
        }
      }
    } keyframes: { _ in
      // Hidden while it blows up, then it bursts out from the ad's middle and fades as it spreads.
      KeyframeTrack(\.visible) {
        LinearKeyframe(0, duration: Motion.duration(PreviewAdPage.inflate + PreviewAdPage.pop / 2))
        LinearKeyframe(1, duration: Motion.duration(0.01))
        LinearKeyframe(1, duration: Motion.duration(PreviewAdPage.spray))
        LinearKeyframe(0, duration: Motion.duration(0.01))
      }
      KeyframeTrack(\.spread) {
        LinearKeyframe(0, duration: Motion.duration(PreviewAdPage.inflate + PreviewAdPage.pop / 2 + 0.01))
        CubicKeyframe(1, duration: Motion.duration(PreviewAdPage.spray))
      }
    }
    .allowsHitTesting(false)
  }
}

private struct PreviewAdSprayState {
  var visible = 0.0
  var spread = 1.0
}

/// A pastel de nata from above: the crust's ring, the custard and its scorched spots.
private struct PreviewTart: View {
  let seed: Int

  var body: some View {
    let spots: [(CGFloat, CGFloat, CGFloat)] = [(-10, -8, 16), (12, 4, 12), (-2, 14, 10), (9, -14, 8)]
    ZStack {
      Circle().fill(Color(red: 0.78, green: 0.5, blue: 0.24))
      Circle().fill(Color(red: 0.99, green: 0.84, blue: 0.42)).padding(9)
      ZStack {
        ForEach(Array(spots.enumerated()), id: \.offset) { index, spot in
          Circle().fill(Color(red: 0.42, green: 0.22, blue: 0.08).opacity(0.8))
            .frame(width: spot.2, height: spot.2)
            .blur(radius: 3)
            .offset(x: spot.0 * (seed == 1 ? -1 : 1), y: spot.1 * (index.isMultiple(of: 2) && seed == 2 ? -1 : 1))
        }
      }
      .frame(width: 92, height: 92)
      .clipShape(Circle().inset(by: 9))
    }
    .frame(width: 92, height: 92)
    .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
  }
}
