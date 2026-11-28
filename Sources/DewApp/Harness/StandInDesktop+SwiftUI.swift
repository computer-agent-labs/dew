#if DEW_E2E
import AppKit
import SwiftUI

// The snapshots' stand-in desktops (UIScenarios.swift's SwiftUI side): in the app, whose root view draws them (Harness/,
// not Testing/: the app doesn't call into the harness's bundle). Kept apart so the AppKit twin runs
// the same scenarios.

/// A fixed stand-in for the desktop under the Liquid Glass frame in snapshots and tests (`AppState.showsStandInDesktop`):
/// the glass shows what's behind the window, which in background mode (a desktop that isn't shown) is nothing at all, and
/// on screen is whatever the user has there. It is drawn inside the window, under the glass, because the glass samples
/// its own window's content even on a hidden desktop, while windows behind it are only composited on a shown one. A
/// diagonal blue → yellow → green → red gradient with white stripes shows the blur, the tint and the glass's edges.
struct StandInDesktopView: View {
  var body: some View {
    LinearGradient(colors: [Color(red: 0.12, green: 0.44, blue: 0.85), Color(red: 0.95, green: 0.69, blue: 0.20),
                            Color(red: 0.17, green: 0.71, blue: 0.45), Color(red: 0.91, green: 0.25, blue: 0.18)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
      .overlay(alignment: .leading) {
        HStack(spacing: 90) {
          ForEach(0..<40, id: \.self) { _ in Color.white.opacity(0.55).frame(width: 30) }
        }
        .fixedSize(horizontal: true, vertical: false)
      }
      .clipped()
      .allowsHitTesting(false)
  }
}

/// The stand-in desktop under the sign-in and setup card in snapshots: the Mac's purple wallpaper (what the design mocks
/// were rendered over), else `StandInDesktopView`. The card fills its window, so this only shows through its glass.
struct SetupStandInDesktop: View {
  @MainActor private static let wallpaper: NSImage? = ["Mac Purple.heic", "Mac Purple.png"].lazy
    .compactMap { NSImage(contentsOfFile: "/System/Library/Desktop Pictures/\($0)") }.first

  var body: some View {
    if let image = Self.wallpaper {
      Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).clipped().allowsHitTesting(false)
    } else {
      StandInDesktopView()
    }
  }
}
#endif
