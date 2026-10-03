import AppKit
import DewCore
import SwiftUI
import WebKit

// The welcome typing view and the sign-in button styles.
// Layout, colors and typing cadence are retained; tasks cancel when the view disappears.
struct WelcomeToAppTypingView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Binding var completed: Bool

  @Binding var welcomeMessageSize: CGSize
  @Binding var startTyping: Bool
  @State private var appear: Bool = false
  @State private var welcomeMessage: String = ""
  @State private var showPinkPink: Bool = false

  let fullWelcomeMessage: String
  let textHeight: CGFloat = 65

  var body: some View {
    VStack(alignment: .trailing, spacing: 0) {
      ZStack(alignment: .leading) {
        Text(fullWelcomeMessage)
          .opacity(0)
          .foregroundColor(Color.red.opacity(0.1))
          .padding(.leading, 15)
        ZStack(alignment: .trailing) {
          Text(welcomeMessage)
            .frame(maxHeight: textHeight)
            .foregroundColor(.primary)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { welcomeMessageSize = $0 }

          ColorfulHighlight()
            .padding(.trailing, -25)
            .padding(.bottom, 25)
            .opacity(showPinkPink || completed ? 1 : 0)
        }
        .overlay(
          RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(palette?.accent ?? .accentMain)
            .frame(width: 4, height: textHeight)
            .opacity(welcomeMessage != fullWelcomeMessage ? 1 : 0)
            .padding(.trailing, -5)
          , alignment: welcomeMessage.isEmpty ? .center : .trailing)
        .padding(.leading, 15)
      }
      .font(.custom("BrandDisplay", size: 55).weight(.bold))
    }
    .opacity(appear || completed ? 1 : 0)
    .task {
      if completed { welcomeMessage = fullWelcomeMessage; return }
      do {
        try await Task.sleep(for: .seconds(1))
        withAnimation(.easeInOut(duration: 0.3).repeatCount(2)) { appear = true }
        try await Task.sleep(for: .seconds(0.6))
        startTyping = true
        try await Task.sleep(for: .seconds(1))
        let delays = [0.0, 0.4, 0.05, 0.05, 0.05, 0.15, 0.1, 0.15, 0.25, 0.2, 0.05, 0.15]
        for (position, character) in fullWelcomeMessage.enumerated() {
          try await Task.sleep(for: .seconds(0.35 * delays[position % delays.count] + 0.08))
          welcomeMessage.append(character)
          let key = position == 7 ? "key spacebar" : "key\(Int.random(in: 1...9))"
          if let asset = NSDataAsset(name: key), let sound = NSSound(data: asset.data) { sound.play() }
        }
        try await Task.sleep(for: .seconds(0.7))
        withAnimation(.easeInOut(duration: 0.5)) { showPinkPink = true }
        try await Task.sleep(for: .seconds(0.5))
        completed = true
      } catch { /* The window disappeared; don't complete the animation in another screen. */ }
    }
  }

}

extension WelcomeToAppTypingView {
  struct ColorfulHighlight: View {
    let lineThickness: CGFloat = 6
    let lineLength: CGFloat = 17

    var body: some View {
      VStack(spacing: 3) {
        Rectangle()
          .fill(Color.swatch.fig)
          .frame(width: lineLength, height: lineThickness)
          .rotationEffect(.init(degrees: 95))

        Rectangle()
          .fill(Color.swatch.raspberry)
          .frame(width: lineLength, height: lineThickness)
          .rotationEffect(.init(degrees: 135))
          .padding(.leading, 33)
          .padding(.bottom, 10)

        Rectangle()
          .fill(Color.swatch.mandarin)
          .frame(width: lineLength, height: lineThickness)
          .rotationEffect(.init(degrees: 10))
          .padding(.leading, 42)
      }
    }
  }
}

struct WelcomeAppleWebView: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct WelcomeSignInButtonStyle: ButtonStyle {
  enum Kind { case signup, login, google, apple, email(disabled: Bool) }
  @Environment(Palette.self) private var palette: Palette?
  let kind: Kind
  init(_ kind: Kind) { self.kind = kind }

  private var style: StandardButtonStyle {
    switch kind {
    case .signup:
      return .init(color: .staticBackground, radius: 7, scaleAmount: 0.98, foregroundColor: .staticBackground,
                   font: .title.weight(.medium), gradient: [.swatch.mandarin, .swatch.raspberry], horizontalPadding: 20, verticalPadding: 10)
    case .login:
      return .init(color: .staticBackground.highlighted(.low), hoveredColor: .staticBackground.highlighted(.mild),
                   pressedColor: .staticBackground, radius: 7, scaleAmount: 0.98, foregroundColor: .secondary,
                   font: .title.weight(.medium), defaultOpacity: 0.7, horizontalPadding: 20, verticalPadding: 10)
    case .google:
      return .init(color: .secondary.opacity(0), hoveredColor: .secondary.opacity(0.1), pressedColor: .primary.opacity(0.05),
                   radius: 7, scaleAmount: 0.98, foregroundColor: .secondary, font: .system(size: 14, weight: .medium),
                   horizontalPadding: 20, verticalPadding: 10, borderLineWidth: 2, borderColor: .secondary.opacity(0.1))
    case .apple:
      return .init(color: .primary, hoveredColor: .primary.opacity(0.7), radius: 7, scaleAmount: 0.98,
                   foregroundColor: Color(nsColor: .textBackgroundColor), font: .system(size: 14, weight: .medium),
                   horizontalPadding: 20, verticalPadding: 10)
    case .email(let disabled):
      return .init(color: disabled ? .secondary.opacity(0.1) : palette?.accent ?? .accentMain,
                   hoveredColor: disabled ? .secondary.opacity(0.2) : nil, radius: 7, scaleAmount: 0.98,
                   foregroundColor: disabled ? .secondary.opacity(0.5) : .staticBackground, font: .system(size: 14, weight: .medium),
                   horizontalPadding: 20, verticalPadding: 10)
    }
  }
  func makeBody(configuration: Configuration) -> some View { style.makeBody(configuration: configuration) }
}
