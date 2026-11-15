import AppKit
import DewCore
import SwiftUI

/// Settings › General › Theme's picture of one look, as a still.
///
/// Each card's picture is the setup's small live copy of the app (`SetupLookThumbnail`): a whole `PreviewWindow` (title
/// bar, workspaces, applets, title, page) laid out at full size and scaled down, two of them for System. Five cards drew
/// six of those on every opening of Settings, and laid them out again on each pass of the page. Here each window of a
/// picture is drawn once into an image (per look, appearance, width, screen scale, the Custom theme and the Locked
/// section, which changes the example's list) and shown as that image; a change of any of those draws it again. Nothing
/// in the picture moves or follows the pointer (the card's hover is its background, outside the picture), so the still
/// looks the same. The window's shadow stays live, round the image, as the live copy draws it: drawn into the image, it
/// fell on every part inside the window (each tile, icon and word), 8–34 % of the picture's pixels off.
///
/// A picture not drawn yet shows the live copy for that pass and is drawn just after, so the first opening looks as
/// today.
///
/// Off by default: the cards draw the live copy (today's path), because the still doesn't look the same. Its words,
/// emoji and favicons are softer than live, 5.6–8.4 % of each picture's pixels off on the front E2E (limit 1 %), and the
/// look must not change. `DEW_SETTINGS_STILL_PREVIEWS=1` turns the stills on.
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
      if let stills = SettingsLookPictures.stills(for: key) {
        SettingsLookPictures.liveThumbnail(look, width: width, stills: stills)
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
  /// `DEW_SETTINGS_STILL_PREVIEWS=1`: the stills; without it, the live copy (the default). Tests set `liveForTests` to
  /// compare both in one run; nil follows the environment.
  static let stillsFromEnvironment = ProcessInfo.processInfo.environment["DEW_SETTINGS_STILL_PREVIEWS"] == "1"
  static var liveForTests: Bool?
  static var live: Bool { liveForTests ?? !stillsFromEnvironment }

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

  /// Each look's windows (`SetupLookThumbnail.faces`), drawn without their shadow.
  private static var cache: [Key: [NSImage]] = [:]
  /// Pictures drawn, and their main-thread time (tests, the perf harness).
  static private(set) var draws = 0
  static private(set) var drawMs = 0.0

  static func stills(for key: Key) -> [NSImage]? { cache[key] }

  /// How many pictures are drawn for this appearance (tests).
  static func drawnCount(dark: Bool) -> Int { cache.keys.filter { $0.dark == dark }.count }

  /// The card's picture: live, or from its windows' stills (their shadows live).
  static func liveThumbnail(_ look: ColorSchemeSetting, width: CGFloat, stills: [NSImage]? = nil) -> some View {
    SetupLookThumbnail(look: look, spec: .example, magicTint: SetupLookThumbnail.defaultMagicTint, width: width, stills: stills)
      .accessibilityHidden(stills != nil)
  }

  /// Draws `key`'s windows into the cache, each without its shadow (the card draws that). The live copy reads the
  /// window's colour scheme and the palette (Custom's theme); the image renderer has neither of its own, so both are
  /// passed.
  static func draw(_ key: Key, palette: Palette?) {
    guard cache[key] == nil else { return }
    // The Custom theme changed between the key and this draw: the card's next pass makes the new key and draws that.
    if let custom = key.custom, custom != (palette?.customTheme ?? .default) { return }
    let t0 = CACurrentMediaTime()
    let faces = SetupLookThumbnail.faces(key.look, dark: key.dark, customTheme: key.custom ?? .default,
                                         magicTint: SetupLookThumbnail.defaultMagicTint)
    var images: [NSImage] = []
    for face in faces {
      let content = SetupLookThumbnail.face(face, spec: .example, width: key.width)
        .environment(\.colorScheme, key.dark ? .dark : .light)
        .environment(palette)
      let renderer = ImageRenderer(content: content)
      renderer.scale = key.scale
      renderer.isOpaque = false
      guard let image = renderer.nsImage else { return }
      images.append(image)
    }
    // A Custom theme being edited makes a new key on each change: keep the latest picture of each card only.
    cache = cache.filter { $0.key.look != key.look || $0.key.dark != key.dark || $0.key.width != key.width || $0.key.scale != key.scale }
    cache[key] = images
    draws += 1
    drawMs += (CACurrentMediaTime() - t0) * 1000
  }

  /// Drops every picture (tests).
  static func reset() { cache.removeAll() }
}
