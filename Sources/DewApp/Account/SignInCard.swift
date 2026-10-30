import AppKit
import DewCore
import SwiftUI

// The signed-out window: the window is the card, 940 × 560 of glass. The left column has the logo, "welcome
// home", the ways to sign in and the footer; the right side shows the app (`SignInAppPreview`). `SignInModalView` fills
// the column for each step of the sign-in.

/// The card's parts, in the order an intro brings them in.
enum SignInCardPart: Int, CaseIterable {
  case logo, title, actions, footer, preview
}

/// How far the card has come in, as one value from 0 (nothing shown) to 1 (all in place), so an intro animation can
/// drive every part from one animated number. Each part comes in over its own stretch of it, one after another. There's
/// no intro yet (designed separately): the card shows at 1.
struct SignInCardReveal: Equatable {
  var progress: Double = 1

  static let shown = SignInCardReveal()

  /// How far `part` has come in (0…1).
  func amount(_ part: SignInCardPart) -> Double {
    let span = 0.4
    let start = Double(part.rawValue) * (1 - span) / Double(SignInCardPart.allCases.count - 1)
    return min(1, max(0, (progress - start) / span))
  }

  var isComplete: Bool { progress >= 1 }
}

extension View {
  /// `part` of the sign-in card as far in as `reveal` says: faded and a little low until it's in.
  func signInReveal(_ part: SignInCardPart, _ reveal: SignInCardReveal) -> some View {
    let amount = reveal.amount(part)
    return opacity(amount).offset(y: (1 - amount) * 8)
  }
}

/// The card's left column.
enum SignInCardMetrics {
  static let columnWidth: CGFloat = 310
}

/// The card's colours: the brand's, fixed in both appearances (as the approved images).
enum SignInCardColors {
  static let mandarin = Color(red: 1, green: 0.588, blue: 0.220)
  static let raspberry = Color(red: 1, green: 0.300, blue: 0.439)
  static let grape = Color(red: 0.56, green: 0.42, blue: 1)
  /// The send button's and the main action's fill.
  static let gradient = LinearGradient(colors: [mandarin, raspberry], startPoint: .leading, endPoint: .trailing)
}

/// The card's layout: the left column (logo at the top, `middle` between, the footer at the bottom) and `slot` on the
/// right, on the window's glass.
struct SignInCard<Middle: View, Slot: View>: View {
  /// The window's corners (`WindowCorners`): the card is the window.
  let cornerRadius: CGFloat
  var reveal = SignInCardReveal.shown
  @ViewBuilder let middle: Middle
  @ViewBuilder let slot: Slot

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        SignInLogo().padding(.top, 34).signInReveal(.logo, reveal)
        Spacer()
        middle
        Spacer()
        SignInFooter().signInReveal(.footer, reveal)
      }
      .frame(width: SignInCardMetrics.columnWidth)
      .padding(.horizontal, 34)
      .padding(.vertical, 30)
      slot
        .padding(20)
        .signInReveal(.preview, reveal)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { SignInGlass(cornerRadius: cornerRadius) }
  }
}

/// The card's glass, and the preview's on it: the frame's fill (the static background, 65 % light / 85 % dark) in
/// regular Liquid Glass with a `GlassRim`, as `PanelGlass` does; the solid background before macOS 26. `shadow`: the
/// floating panel's faint shadow around it, for glass sitting on the card.
struct SignInGlass: View {
  let cornerRadius: CGFloat
  var shadow = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    ZStack {
      if LiquidGlass.isAvailable {
        FrameGlass(fill: .staticBackground, shape: shape)
          .overlay { GlassRim(cornerRadius: cornerRadius) }
      } else {
        shape.fill(Color.staticBackground)
          .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
      }
    }
    .background { if shadow { GlassPanelShadow(shape: shape) } }
  }
}

/// The Dew logo and name.
struct SignInLogo: View {
  var size: CGFloat = 22

  var body: some View {
    HStack(spacing: 7) {
      DewImage.logoIcon.resizable().scaledToFit().frame(height: size)
      Text(verbatim: "Dew").font(DewFont.display(size * 0.82, weight: .semibold)).foregroundStyle(.primary)
    }
    .accessibilityElement(children: .combine)
  }
}

/// "welcome home", on two lines, with the brand's three-stroke spark at its top right.
struct SignInWelcomeTitle: View {
  var size: CGFloat = 50

  var body: some View {
    Text(verbatim: "welcome\nhome")
      .font(DewFont.display(size, weight: .bold))
      .lineSpacing(-size * 0.18)
      .foregroundStyle(.primary)
      .fixedSize()
      .overlay(alignment: .topTrailing) { SignInSpark(size: size) }
      .accessibilityLabel(Text(verbatim: "welcome home"))
  }
}

/// The brand's three strokes at the top right of a hero line ("welcome home", setup's "you're in,"), for type of `size`.
struct SignInSpark: View {
  let size: CGFloat

  var body: some View {
    ZStack {
      Capsule().fill(SignInCardColors.grape).frame(width: size * 0.06, height: size * 0.22)
        .rotationEffect(.degrees(10)).offset(x: -size * 0.06, y: -size * 0.04)
      Capsule().fill(SignInCardColors.raspberry).frame(width: size * 0.06, height: size * 0.2)
        .rotationEffect(.degrees(55)).offset(x: size * 0.06, y: size * 0.04)
      Capsule().fill(SignInCardColors.mandarin).frame(width: size * 0.06, height: size * 0.16)
        .rotationEffect(.degrees(95)).offset(x: size * 0.1, y: size * 0.2)
    }
    .offset(x: size * 0.22, y: -size * 0.08)
    .accessibilityHidden(true)
  }
}

/// A step's heading in the column, where "welcome home" was ("Check your email").
struct SignInStepTitle: View {
  let text: String

  var body: some View {
    Text(text)
      .font(DewFont.display(30, weight: .bold))
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// The column's buttons, full width: Google's light glass, Apple's black (white in dark), the brand's gradient for a
/// step's main action, and a quiet one for the rest. Setup's steps: `action`, the step's main action (40 pt, semibold,
/// a light rim and the gradient's glow; never faded), and `quiet`, plain text under it ("Start fresh", "Not now").
struct SignInCardButtonStyle: ButtonStyle {
  enum Kind { case google, apple, primary, secondary, action, quiet }
  let kind: Kind
  init(_ kind: Kind) { self.kind = kind }

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    switch kind {
    case .action: action(configuration)
    case .quiet: quiet(configuration)
    default: card(configuration)
    }
  }

  private func card(_ configuration: Configuration) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return configuration.label
      .font(.system(size: 14, weight: .medium))
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 10)
      .padding(.horizontal, 12)
      .foregroundStyle(foreground(dark: dark))
      .background {
        switch kind {
        case .apple:
          shape.fill(dark ? Color.white : Color.black)
        case .primary:
          shape.fill(SignInCardColors.gradient)
        default:
          shape.fill(Color.white.opacity(dark ? 0.1 : 0.75))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
        }
      }
      .contentShape(shape)
      .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.5)
      .scaleEffect(configuration.isPressed ? 0.985 : 1)
  }

  private func action(_ configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return configuration.label
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(.white)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .frame(height: 40)
      .background {
        shape.fill(SignInCardColors.gradient)
          .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 1) }
          .shadow(color: SignInCardColors.raspberry.opacity(0.25), radius: 8, y: 3)
      }
      .contentShape(shape)
      .opacity(configuration.isPressed ? 0.85 : 1)
      .scaleEffect(configuration.isPressed ? 0.985 : 1)
  }

  private func quiet(_ configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .frame(height: 30)
      .contentShape(Rectangle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }

  private func foreground(dark: Bool) -> Color {
    switch kind {
    case .google, .secondary, .quiet: return .primary
    case .apple: return dark ? .black : .white
    case .primary, .action: return .white
    }
  }
}

/// A field in its well with the arrow that sends it (the email, a pasted link, a name).
struct SignInFieldRow<Field: View>: View {
  /// E2E ids of the field's well (a probe on a plain text field itself lands in the field's own scroll view) and of
  /// the arrow.
  let fieldID: String
  let buttonID: String
  var disabled = false
  /// A click in the well, around the field: focus it.
  var focus: () -> Void = {}
  let submit: () -> Void
  @ViewBuilder let field: Field
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    HStack(spacing: 8) {
      field
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
          shape.fill(Color.primary.opacity(dark ? 0.08 : 0.05))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
            .contentShape(shape)
            .onTapGesture(perform: focus)
        }
        .e2eFrame(fieldID)
      Button(action: submit) {
        Image(systemName: "arrow.right")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 40, height: 38)
          .background { shape.fill(SignInCardColors.gradient) }
          .contentShape(shape)
      }
      .buttonStyle(SignInPressStyle())
      .disabled(disabled)
      .accessibilityLabel(Text(verbatim: "Continue"))
      .e2eFrame(buttonID)
    }
  }
}

/// A press on a button that draws its own look (the arrow).
struct SignInPressStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.5)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
  }
}

/// "or", between the providers and the email.
struct SignInOrDivider: View {
  var body: some View {
    HStack(spacing: 8) {
      Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
      Text("or").font(.system(size: 12)).foregroundStyle(.secondary)
      Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
    }
  }
}

/// "© Computer Agent Labs, Inc. <year> · Privacy Policy" (the policy opens in the default browser: signed out, the
/// app has no pages to open it in).
struct SignInFooter: View {
  var body: some View {
    HStack(spacing: 0) {
      Text(verbatim: "© Computer Agent Labs, Inc. \(Calendar.current.component(.year, from: Date())) · ")
      Button { NSWorkspace.shared.open(DewURLs.privacyPolicy) } label: {
        Text("Privacy Policy").underline()
      }
      .buttonStyle(.plain)
      .e2eFrame("signin.privacyPolicy")
    }
    .font(.system(size: 11))
    .foregroundStyle(.secondary.opacity(0.8))
  }
}
