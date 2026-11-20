import AppKit
import DewCore

/// The twin's name for the member card's statics that shared code reads (DewCore/Onboarding/MemberCard.swift is SwiftUI;
/// the twin's card is `TwinMemberCardView`).
enum MemberCard {
  static let size = CGSize(width: 256, height: 404)
  /// The notches' radius.
  static let notch: CGFloat = 15
  /// The most the card turns, either way, about each axis.
  static let maxTilt = 13.0
  /// The tint's opacity over the window's glass (peach in light, carbon in dark).
  static let frostTint = (light: 0.86, dark: 0.66)

  /// The name on the card: the profile's name, else the part of its email before "@", else "friend".
  static func name(for profile: DewAccount.Profile?) -> String {
    let name = profile?.name.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty { return name }
    return profile?.email.split(separator: "@").first.map(String.init) ?? "friend"
  }

  /// "<Name>'s Dew member card.png", with no "/" or ":" (they can't be in a file name).
  static func fileName(for name: String) -> String {
    var safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespaces)
    // Never a hidden file, and well within a file name's 255 bytes.
    while safe.hasPrefix(".") { safe = String(safe.dropFirst()).trimmingCharacters(in: .whitespaces) }
    while safe.utf8.count > 200 { safe.removeLast() }
    safe = safe.trimmingCharacters(in: .whitespaces)
    return safe.isEmpty ? "My Dew member card.png" : "\(safe)'s Dew member card.png"
  }

  /// `fileName` in `folder`, as "… (2).png", "… (3).png" when it's taken.
  static func freeURL(in folder: URL, fileName: String) -> URL {
    let base = (fileName as NSString).deletingPathExtension
    var url = folder.appendingPathComponent(fileName)
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent("\(base) (\(n)).png")
      n += 1
    }
    return url
  }
}

#if DEBUG
/// Snapshots: the mascots' sheet (SetupSnapshots+SwiftUI.swift's `MascotSheet`).
@MainActor
enum MascotSheet {
  static func write(dark: Bool) {}
}
#endif
