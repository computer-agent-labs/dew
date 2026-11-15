import AppKit
import DewCore
import SwiftUI

/// Settings › General › Theme's picture of one look, as a still.
///
/// Each card's picture is the setup's small live copy of the app (`SetupLookThumbnail`): a whole `PreviewWindow` (title
/// bar, workspaces, applets, title, page) laid out at full size and scaled down, two of them for System. Five cards drew
/// six of those on every opening of Settings, and laid them out again on each pass of the page. Here each picture is
/// drawn once into an image (per look, appearance, width, screen scale, the Custom theme and the Locked section, which
/// changes the example's list) and shown as that image; a change of any of those draws it again. Nothing in the picture
/// moves or follows the pointer (the card's hover is its background, outside the picture), so the still looks the same.
///
/// A picture not drawn yet shows the live copy for that pass and is drawn just after, so the first opening looks as
/// today. `DEW_SETTINGS_LIVE_PREVIEWS=1` keeps the live copy always (today's path).
struct SettingsLookPicture: View {
  let look: ColorSchemeSetting
  let width: CGFloat
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(Palette.self) private var palette: Palette?
  /// The last picture drawn for this card: set after a draw, so the card reads the cache again.
  @State private var drawn: SettingsLookPictures.Key?

  var body: some View {
    if SettingsLookPictures.live {
      SettingsLookPictures.liveThumbnail(look, width: width)
    } else {
      let key = SettingsLookPictures.Key(look: look, width: width, dark: colorScheme == .dark, scale: displayScale,
                                         custom: look == .custom ? (palette?.customTheme ?? .default) : nil,
                                         lockedSection: LockedSection.isEnabled)
      let _ = drawn
      if let image = SettingsLookPictures.image(for: key) {
        SettingsLookPictures.still(image, width: width)
      } else {
        SettingsLookPictures.liveThumbnail(look, width: width)
          .task(id: key) {
            SettingsLookPictures.draw(key, palette: palette)
            drawn = key
          }
      }
    }
  }
}

/// The drawn pictures of Settings' theme cards (`SettingsLookPicture`).
@MainActor enum SettingsLookPictures {
  /// `DEW_SETTINGS_LIVE_PREVIEWS=1`: the live copy, as before. Tests flip `liveForTests` to compare both in one run.
  static let liveFromEnvironment = ProcessInfo.processInfo.environment["DEW_SETTINGS_LIVE_PREVIEWS"] == "1"
  static var liveForTests = false
  static var live: Bool { liveFromEnvironment || liveForTests }

  /// Room round the picture for its shadow (`SetupLookThumbnail`'s 3 pt blur, 1 pt down), drawn into the image too.
  static let shadowRoom: CGFloat = 8

  struct Key: Hashable {
    var look: ColorSchemeSetting
    var width: CGFloat
    var dark: Bool
    var scale: CGFloat
    /// Custom's theme (its colours, gradient, grain, appearance); nil for the other looks.
    var custom: CustomTheme?
    /// `SetupPreviewSpec.example` lists New Page in another place with the Locked section on.
    var lockedSection: Bool
  }

  private static var cache: [Key: NSImage] = [:]
  /// Pictures drawn, and their main-thread time (tests, the perf harness).
  static private(set) var draws = 0
  static private(set) var drawMs = 0.0

  static func image(for key: Key) -> NSImage? { cache[key] }

  /// How many pictures are drawn for this appearance (tests).
  static func drawnCount(dark: Bool) -> Int { cache.keys.filter { $0.dark == dark }.count }

  static func liveThumbnail(_ look: ColorSchemeSetting, width: CGFloat) -> some View {
    SetupLookThumbnail(look: look, spec: .example, magicTint: SetupLookThumbnail.defaultMagicTint, width: width)
  }

  /// The image at the picture's place: its own size plus the shadow's room, laid out at the picture's size (the shadow
  /// overhangs, as the live copy's does).
  static func still(_ image: NSImage, width: CGFloat) -> some View {
    let height = width * 69 / 130
    return Image(nsImage: image)
      .resizable()
      .frame(width: width + 2 * shadowRoom, height: height + 2 * shadowRoom)
      .frame(width: width, height: height)
      .accessibilityHidden(true)
  }

  /// Draws `key`'s picture into the cache. The live copy reads the window's colour scheme and the palette (Custom's
  /// theme); the image renderer has neither of its own, so both are passed.
  static func draw(_ key: Key, palette: Palette?) {
    guard cache[key] == nil else { return }
    // The Custom theme changed between the key and this draw: the card's next pass makes the new key and draws that.
    if let custom = key.custom, custom != (palette?.customTheme ?? .default) { return }
    let t0 = CACurrentMediaTime()
    let content = liveThumbnail(key.look, width: key.width)
      .padding(shadowRoom)
      .environment(\.colorScheme, key.dark ? .dark : .light)
      .environment(palette)
    let renderer = ImageRenderer(content: content)
    renderer.scale = key.scale
    renderer.isOpaque = false
    guard let image = renderer.nsImage else { return }
    // A Custom theme being edited makes a new key on each change: keep the latest picture of each card only.
    cache = cache.filter { $0.key.look != key.look || $0.key.dark != key.dark || $0.key.width != key.width || $0.key.scale != key.scale }
    cache[key] = image
    draws += 1
    drawMs += (CACurrentMediaTime() - t0) * 1000
  }

  /// Drops every picture (tests).
  static func reset() { cache.removeAll() }
}
