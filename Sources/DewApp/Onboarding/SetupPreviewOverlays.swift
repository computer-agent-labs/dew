import AppKit
import DewCore
import SwiftUI

// What a setup step puts on or beside the app preview: Lazy Search over the page (The basics), the Dock (Pick your
// icon), macOS's default-browser prompt (Default browser), the app in each look (Look's tiles) and the member card
// (Welcome).

/// Lazy Search over the window, where and as big as the app opens it (`SetupPreviewSpec.lazySearchFrame`;
/// 2026-11-18: it sat over the page alone, near its top): the search engine picked, and Dew Agent's row while AI is on. No
/// "Look it up" row: it's off the bar (2026-11-12). The card's own sizes (`LazySearchView`): a 60 pt field with an 18 pt query, 45 pt rows.
struct PreviewLazySearch: View {
  let search: SetupPreviewSpec.LazySearch
  let theme: PreviewTheme
  /// The selected row's fill: the page's colour, as the sidebar's selection.
  let selection: Color
  static let query = "best pastel de nata in lisbon"

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    let frame = SetupPreviewSpec.lazySearchFrame
    ZStack(alignment: .topLeading) {
      // The whole window dims under it, as the app's backdrop does.
      Color.black.opacity(theme.dark ? 0.3 : 0.14)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 12) {
          Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium)).foregroundStyle(theme.text)
          Text(verbatim: Self.query).font(.system(size: 18)).foregroundStyle(theme.text)
          Spacer()
        }
        .padding(.leading, 20.5)
        .frame(height: 60)
        Divider().opacity(0.5)
        VStack(spacing: 0) {
          row(.icon(search.searchIcon), title: Self.query, hint: search.search, selected: !(search.aiLit && search.ai))
          if search.ai {
            row(.symbol("bubble.left.and.text.bubble.right"), title: "Ask AI about this page", hint: "Tab", selected: search.aiLit)
              .transition(.opacity.combined(with: .move(edge: .top)))
          }
          row(.icon(.asset("nytcooking")), title: "Pastéis de nata · NYT Cooking", hint: "Open page")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .animationWrapper(.easeInOut(duration: 0.22), value: search.ai)
      }
      .frame(width: frame.width)
      .background {
        shape.fill(theme.dark ? Color(white: 0.17).opacity(0.96) : Color(white: 0.957).opacity(0.96))
          .liquidGlass(in: shape)
          .overlay { shape.strokeBorder(theme.dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06), lineWidth: 0.5) }
          .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
      }
      .offset(x: frame.minX, y: frame.minY)
    }
  }

  private enum RowIcon { case icon(SetupPreviewSpec.Icon), symbol(String) }

  private func row(_ icon: RowIcon, title: String, hint: String, selected: Bool = false) -> some View {
    HStack(spacing: 12) {
      switch icon {
      case .icon(let icon): PreviewFavicon(icon, size: 18)
      case .symbol(let name): Image(systemName: name).font(.system(size: 16)).foregroundStyle(SetupColors.grape).frame(width: 18)
      }
      Text(verbatim: title).font(.system(size: 15)).foregroundStyle(theme.text).lineLimit(1)
      Spacer()
      Text(verbatim: hint).font(.system(size: 14)).foregroundStyle(theme.text.opacity(0.6))
    }
    .padding(.horizontal, 14)
    .frame(height: 45)
    .background { if selected { PreviewEmbossed(fill: selection, cornerRadius: 10) } }
  }
}

/// The Mac's Dock along the window's foot (Pick your icon): a few of the Mac's own apps, then Dew in the icon picked,
/// running, with its name over it as the Dock shows it under the pointer. Light or dark with the preview (the look
/// picked), the icon's Dark picture in Dark (2026-11-18). Drawn in the preview window's points
/// (`SetupPreviewSpec.windowSize`), scaled with it.
struct PreviewDock: View {
  /// `AppIconController.Choice`'s raw value.
  let icon: String
  @Environment(\.colorScheme) private var colorScheme

  /// Its neighbours, by bundle id; the ones this Mac doesn't have are left out.
  private static let neighbours = ["com.apple.finder", "com.apple.mail", "com.apple.MobileSMS", "com.apple.iCal", "com.apple.Notes"]
  /// A tile's picture (the icon's 1024 grid, its art 824 of it) and the gap between tiles.
  private static let tile: CGFloat = 76
  private static let gap: CGFloat = 2

  var body: some View {
    let dark = colorScheme == .dark
    let choice = AppIconController.Choice(rawValue: icon) ?? .dew
    let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      HStack(spacing: Self.gap) {
        ForEach(Self.neighbours, id: \.self) { id in
          if let image = SetupIconCache.image(at: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)) {
            picture(image)
          }
        }
        Rectangle().fill((dark ? Color.white : Color.black).opacity(0.18)).frame(width: 1, height: 52).padding(.horizontal, 8)
        picture(choice.image(dark: dark))
          .overlay(alignment: .bottom) {
            Circle().fill(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.7)).frame(width: 5, height: 5).offset(y: 7)
          }
          .overlay(alignment: .top) { label(dark: dark).fixedSize().offset(y: -40) }
          .e2eFrame("setup.preview.dockIcon")
      }
      .padding(.horizontal, 10)
      .padding(.top, 6)
      .padding(.bottom, 12)
      .background {
        shape.fill((dark ? Color(white: 0.12) : Color(white: 0.98)).opacity(0.55))
          .liquidGlass(in: shape)
          .overlay { shape.strokeBorder((dark ? Color.white : Color.black).opacity(0.12), lineWidth: 1) }
          .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
      }
      .padding(.bottom, 18)
    }
    .animation(Motion.scaled(.easeInOut(duration: 0.2)), value: icon)
  }

  private func picture(_ image: NSImage?) -> some View {
    Group {
      if let image { Image(nsImage: image).resizable().interpolation(.high) } else { Color.clear }
    }
    .frame(width: Self.tile, height: Self.tile)
  }

  /// "Dew" over its tile, in the Dock's name bubble.
  private func label(dark: Bool) -> some View {
    Text(verbatim: "Dew")
      .font(.system(size: 17, weight: .medium))
      .foregroundStyle(dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85))
      .padding(.horizontal, 14)
      .frame(height: 30)
      .background {
        Capsule().fill((dark ? Color(white: 0.16) : Color(white: 0.97)).opacity(0.9))
          .overlay { Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
          .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
      }
  }
}

/// macOS's own default-browser prompt (what the system shows), over the app: the step says it's coming, and the pointer
/// rests on the button to click.
struct DefaultBrowserAlert: View {
  /// The browser macOS will offer to keep.
  let current: String
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
    ZStack {
      Color.black.opacity(dark ? 0.18 : 0.08)
      VStack(spacing: 14) {
        SetupAppIcon(image: SetupAppIcon.dew, size: 64)
        Text(verbatim: "Do you want to change your default web browser to “Dew” or keep using “\(current)”?")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(.primary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 8) {
          Text(verbatim: "Use “Dew”")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(Capsule().fill(Color(red: 0, green: 0.48, blue: 1)))
            .overlay(alignment: .center) {
              // The pointer resting on it: what to click when the real one shows.
              ZStack {
                Image(systemName: "cursorarrow").font(.system(size: 26, weight: .black)).foregroundStyle(.white)
                Image(systemName: "cursorarrow").font(.system(size: 22, weight: .regular)).foregroundStyle(.black)
              }
              .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
              .offset(x: 62, y: 22)
            }
          Text(verbatim: "Keep “\(current)”")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
      }
      .padding(24)
      .frame(width: 330)
      .background {
        shape.fill((dark ? Color(white: 0.16) : Color(white: 0.97)).opacity(0.92))
          .liquidGlass(in: shape)
          .shadow(color: .black.opacity(0.35), radius: 40, y: 16)
      }
      // Centred over the page rather than the window, so the sidebar still reads as the app behind it.
      .offset(x: 152)
    }
  }
}

/// While macOS's real default-browser prompt is up, over the preview (`SetupPreviewSpec.Overlay.macOSAsking`): the
/// window dims (and blurs, `PreviewWindow`) under "Answer macOS's prompt" with a spinner. Drawn in the preview window's
/// points (`SetupPreviewSpec.windowSize`), scaled with it.
struct MacOSAskingOverlay: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    ZStack {
      Color.black.opacity(dark ? 0.35 : 0.18)
      HStack(spacing: 12) {
        MacOSAskingSpinner().frame(width: 22, height: 22)
        Text(verbatim: "Answer macOS’s prompt")
      }
      .font(.system(size: 22, weight: .semibold))
      .foregroundStyle(dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85))
      .padding(.horizontal, 24)
      .frame(height: 54)
      .background {
        Capsule().fill(dark ? SetupColors.ink : SetupColors.paper)
          .overlay { Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
          .shadow(color: .black.opacity(dark ? 0.4 : 0.18), radius: 16, y: 6)
      }
    }
  }
}

/// A small spinner that draws at any scale (the system's is AppKit's, which a scaled preview doesn't scale); still with
/// Reduce Motion.
private struct MacOSAskingSpinner: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(paused: reduceMotion)) { context in
      let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
      Circle()
        .trim(from: 0, to: 0.72)
        .stroke(SetupColors.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .rotationEffect(.degrees(reduceMotion ? 0 : turn * 360))
    }
  }
}

/// The app, small and real, in one look (Look's tiles, and Settings › General › Theme's): the preview at about a quarter
/// of its size, its sidebar (what the look changes) with its applets and title, the page's top and its search bar; no
/// rows, so nothing is cut in half.
struct SetupLookThumbnail: View {
  let look: ColorSchemeSetting
  let spec: SetupPreviewSpec
  /// Magic's tint (the page's colour).
  let magicTint: Color
  /// The picture's width (the setup's tiles: 130 pt); the height and the app's scale follow.
  var width: CGFloat = 130
  /// Each window's app drawn once (`app`), in `faces` order (Settings' stills, `SettingsLookPicture`); nil draws them
  /// live. The window's frame, edge and shadow stay live either way: the shadow drawn into a still fell on every part of
  /// the window.
  var stills: [NSImage]?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(Palette.self) private var palette: Palette?

  /// Magic's tint when there's no page colour to take (the setup, Settings): a violet.
  static let defaultMagicTint = Color(red: 0.36, green: 0.13, blue: 1.0)

  /// One window of the picture, without its shadow: its appearance, Magic's tint, Custom's theme (its frame).
  struct Face: Hashable {
    var dark: Bool
    var tint: Color?
    var custom: CustomTheme?
  }

  /// The windows `look` shows, back to front: one, or two for System (light, then dark over the sidebar's right half).
  static func faces(_ look: ColorSchemeSetting, dark: Bool, customTheme: CustomTheme, magicTint: Color) -> [Face] {
    switch look {
    case .magic: return [Face(dark: dark, tint: magicTint.opacity(dark ? 0.3 : 0.26))]
    case .custom:
      // The Custom theme's own frame (its gradient and grain) round the little app, in its appearance.
      let customDark = customTheme.appearance == .auto ? dark : customTheme.appearance == .dark
      return [Face(dark: customDark, custom: customTheme)]
    case .light: return [Face(dark: false)]
    case .dark: return [Face(dark: true)]
    // Split down the sidebar's middle, so each half shows a real half sidebar.
    case .system: return [Face(dark: false), Face(dark: true)]
    }
  }

  var body: some View {
    let faces = Self.faces(look, dark: colorScheme == .dark, customTheme: palette?.customTheme ?? .default, magicTint: magicTint)
    if faces.count == 2 {
      ZStack {
        window(faces[0], at: 0)
        window(faces[1], at: 1)
          .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black, location: 0.35)],
                           startPoint: .leading, endPoint: .trailing)
          }
      }
    } else {
      window(faces[0], at: 0)
    }
  }

  private func window(_ face: Face, at index: Int) -> some View {
    Self.face(face, spec: spec, width: width, still: stills.flatMap { $0.indices.contains(index) ? $0[index] : nil })
      .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
  }

  /// The app's scale in a picture `width` wide.
  static func appScale(width: CGFloat) -> CGFloat { 0.29 * width / 130 }

  /// The app in one window, at full size, cut to the part a picture `width` wide shows: what Settings draws into a still
  /// at the picture's pixel scale (`appScale` × the screen's), so its words and icons are drawn at their small size, as
  /// the live copy draws them, not drawn large and shrunk.
  static func app(_ face: Face, spec: SetupPreviewSpec, width: CGFloat) -> some View {
    let scale = appScale(width: width)
    var spec = spec
    spec.frameTint = face.tint
    spec.customTheme = face.custom
    spec.highlights = []
    spec.overlay = nil
    spec.toast = nil
    spec.items = []
    spec.pageVeil = 0
    return PreviewWindow(spec: spec)
      .environment(\.colorScheme, face.dark ? .dark : .light)
      .frame(width: width / scale, height: width * 69 / 130 / scale, alignment: .topLeading)
      .clipped()
  }

  /// One window at `width`, clipped to its corners with its edge, and no shadow (`window` adds it). `still`: the app
  /// drawn once (`app`), in place of the live one.
  static func face(_ face: Face, spec: SetupPreviewSpec, width: CGFloat, still: NSImage? = nil) -> some View {
    let shape = RoundedRectangle(cornerRadius: 6 * width / 130, style: .continuous)
    let dark = face.dark
    return Group {
      if let still {
        Image(nsImage: still).resizable().frame(width: width, height: width * 69 / 130)
      } else {
        app(face, spec: spec, width: width)
          .scaleEffect(appScale(width: width), anchor: .topLeading)
          .frame(width: width, height: width * 69 / 130, alignment: .topLeading)
          .clipped()
      }
    }
    .background {
      ZStack {
        if let theme = face.custom {
          CustomThemeSwatch(theme: theme).environment(\.colorScheme, dark ? .dark : .light)
        } else {
          dark ? Color(white: 0.15) : Color(white: 0.965)
        }
        if let tint = face.tint { tint }
      }
    }
    .clipShape(shape)
    .overlay { shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.1), lineWidth: 1) }
  }
}
