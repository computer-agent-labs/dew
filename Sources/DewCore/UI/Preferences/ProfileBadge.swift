import SwiftUI

extension ProfileColor {
  /// The brand colour of the same name.
  public var color: Color {
    switch self {
    case .red: return .brandRed
    case .orange: return .brandOrange
    case .yellow: return Swatch.yellow
    case .green: return Swatch.green
    case .teal: return Swatch.teal
    case .blue: return Swatch.blue
    case .purple: return .brandPurple
    case .pink: return Swatch.pink
    }
  }

  public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// A profile's badge: its first letter on its colour, `size` across.
public struct ProfileBadge: View {
  let profile: BrowserProfile
  let size: CGFloat

  public init(profile: BrowserProfile, size: CGFloat = 18) {
    self.profile = profile
    self.size = size
  }

  public var body: some View {
    Circle()
      .fill(profile.color.color)
      .overlay {
        Text(profile.initial)
          .font(.system(size: size * 0.55, weight: .semibold, design: .rounded))
          // White where it reads: the light profile colours (blue #82b6f5) take a dark letter.
          .foregroundColor(Color.white.readable(on: profile.color.color))
      }
      .frame(width: size, height: size)
      .accessibilityLabel(profile.name)
  }
}
