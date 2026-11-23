import AppKit
import DewCore
import SwiftUI

#if DEBUG
/// Snapshots: the 94 member-card mascots (`MemberMascot.all`, in order) on a sheet, each drawn as the card draws it
/// (pixel art, no smoothing, on the card's tint) with its pet name and what it shows under it (`mascots-light.png`,
/// `mascots-dark.png`).
struct MascotSheet: View {
  let dark: Bool

  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(118), spacing: 8), count: 10), spacing: 10) {
      ForEach(Array(MemberMascot.all.enumerated()), id: \.offset) { index, mascot in
        VStack(spacing: 4) {
          DewImage.mascot(mascot.key).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
            .frame(width: 100, height: 100)
          Text(verbatim: "\(index + 1). \(mascot.name)\n\(mascot.description)")
            .font(.system(size: 10, weight: .medium)).lineLimit(2).truncationMode(.tail)
            .multilineTextAlignment(.center).frame(width: 118, height: 28, alignment: .top)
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
    let renderer = ImageRenderer(content: MascotSheet(dark: dark))
    renderer.scale = 1
    guard let cg = renderer.cgImage,
          let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
    try? data.write(to: UIScenarios.snapshotDir.appendingPathComponent("mascots-\(dark ? "dark" : "light").png"))
  }
}
#endif
