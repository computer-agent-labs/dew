#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

#if DEBUG
/// Snapshots: all 162 member-card mascots (`MemberMascot.all`, numbered in order) in their windows with their pet-name
/// stickers, as the card draws them, one sheet per window shape (`mascots-<arch|ticket>-<light|dark>.png`). Mascot i
/// stands in its kind's landscape pool[i % pool.count], so every landscape shows in both shapes and no space thing is
/// on a daytime one: the fit check for the art.
struct MascotSheet: View {
  let dark: Bool
  let window: MemberWindow

  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(134), spacing: 10), count: 12), spacing: 12) {
      ForEach(Array(MemberMascot.all.enumerated()), id: \.offset) { index, mascot in
        let pool = MemberLandscape.pool(space: MemberMascot.isSpace(mascot.key))
        VStack(spacing: 2) {
          MemberWindowSample(look: MemberLook(mascot: mascot.key, landscape: pool[index % pool.count], window: window))
            .scaleEffect(0.6, anchor: .topLeading)
            .frame(width: 130, height: 131, alignment: .topLeading)
          Text(verbatim: "\(index + 1). \(mascot.name)")
            .font(.system(size: 10, weight: .medium)).lineLimit(1)
            .frame(width: 134, alignment: .center)
        }
      }
    }
    .padding(16)
    .foregroundStyle(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.75))
    .background(Swatch.peachCarbon.opacity(dark ? 0.9 : 1))
    .background(dark ? Color.black : Color.white)
    .environment(\.colorScheme, dark ? .dark : .light)
  }

  @MainActor static func write(dark: Bool) {
    for window in MemberWindow.allCases {
      let renderer = ImageRenderer(content: MascotSheet(dark: dark, window: window))
      renderer.scale = 2
      guard let cg = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
      try? data.write(to: UIScenarios.snapshotDir.appendingPathComponent("mascots-\(window.rawValue)-\(dark ? "dark" : "light").png"))
    }
  }
}
#endif
