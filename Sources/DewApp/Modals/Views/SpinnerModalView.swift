import DewCore
import SwiftUI

/// `.spinner(reason:)`: a full-window overlay (`PageFrost`; before macOS 26 black 0.2 + a
/// within-window glass blur) with the reason's emoji, its text with an animated ellipsis (1 s interval), and — after
/// 3 s — "This could take up to a few minutes.".
struct SpinnerModalView: View {
  let reason: SpinnerReason

  @State private var appeared = false
  @State private var longAppear = false
  @State private var ellipsisCount = 0

  private var ellipsis: String { String(repeating: ".", count: ellipsisCount) }

  var body: some View {
    VStack(spacing: 25) {
      IconGlyph(icon: .symbol(reason.emoji), font: .system(size: 50).bold(), size: 55)

      VStack(spacing: 10) {
        Text(reason.text + ellipsis)
          .font(.system(size: 28, weight: .bold, design: .default))
          .multilineTextAlignment(.center)

        Text("This could take up to a few minutes.")
          .foregroundColor(.secondary)
          .font(.title3.weight(.light))
          .multilineTextAlignment(.center)
          .frame(maxWidth: 600)
          .scaleEffect(longAppear ? 1 : 0.01)
          .animationWrapper(.spring(), value: longAppear)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .compositingGroup()
    .background(
      ZStack {
        if LiquidGlass.isAvailable {
          PageFrost()
        } else {
          Color.black.opacity(0.2)
          GlassEffect(blendingMode: .withinWindow)
        }
      }
      .opacity(appeared ? 1 : 0)
      .animationWrapper(.easeInOut(duration: 0.3), value: appeared)
    )
    .task {
      appeared = true
      let start = Date()
      while !Task.isCancelled {
        ellipsisCount = (ellipsisCount + 1) % 4
        if !longAppear, Date().timeIntervalSince(start) >= 3 { longAppear = true }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
      }
    }
  }
}
