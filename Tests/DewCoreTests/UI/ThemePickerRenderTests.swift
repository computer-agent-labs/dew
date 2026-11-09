import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Off-screen renders of the theme picker (`ThemePickerView`) and of the Custom theme on a window (the real
/// `ThemeFrameFill` round a stand-in sidebar and page). Set `DEW_THEME_RENDER_DIR`, or create
/// `/tmp/dew-theme-render`, to write PNGs (the folder is printed as `THEME_RENDER_DIR=<path>`).
@MainActor
final class ThemePickerRenderTests: XCTestCase {
  private func palette(_ theme: CustomTheme) -> Palette {
    let palette = Palette(setting: .custom)
    palette.customTheme = theme
    return palette
  }

  private static func preset(_ name: String) -> CustomTheme.Preset {
    CustomTheme.presetPages.flatMap { $0 }.first { $0.name == name }!
  }

  private static var sunrise: CustomTheme {
    var theme = CustomTheme.default.taking(CustomTheme.gradientPresets[0])
    theme.grain = 0.35
    return theme
  }

  func testPickerStates() throws {
    for (name, theme, dark) in [("picker-sunrise-light", Self.sunrise, false), ("picker-sunrise-dark", Self.sunrise, true),
                                ("picker-mandarin-light", CustomTheme.default, false),
                                ("picker-aurora-dark", CustomTheme.default.taking(Self.preset("Aurora")), true)] {
      var theme = theme
      theme.appearance = dark ? .dark : .light
      let rep = try draw(PickerCard(theme: theme), name: name, palette: palette(theme), dark: dark)
      XCTAssertEqual(rep.size.width, ThemePickerView.width, accuracy: 0.5)
    }
  }

  /// The wave from flat to full and the dial's stops (a flat line whose wave grows with the
  /// intensity; a bigger dial with 10 stops).
  func testIntensityAndGrainLevels() throws {
    for (intensity, grain) in [(0.0, 0.0), (0.25, 0.3), (0.55, 0.5), (0.8, 0.8), (1.0, 1.0)] {
      for dark in [false, true] {
        var theme = Self.sunrise
        theme.intensity = intensity
        theme.grain = grain
        theme.appearance = dark ? .dark : .light
        let name = "controls-\(Int(intensity * 100))-\(Int(grain * 10))-\(dark ? "dark" : "light")"
        _ = try draw(PickerCard(theme: theme), name: name, palette: palette(theme), dark: dark)
      }
    }
  }

  func testWindows() throws {
    for (name, base, dark, picker) in [("window-sunrise-light-picker", Self.sunrise, false, true),
                                       ("window-sunrise-dark-picker", Self.sunrise, true, true),
                                       ("window-sunrise-light", Self.sunrise, false, false),
                                       ("window-sky-light", CustomTheme.default.taking(Self.preset("Sky")), false, false),
                                       ("window-dusk-dark", CustomTheme.default.taking(Self.preset("Dusk")), true, false),
                                       ("window-orchard-light-picker", CustomTheme.default.taking(Self.preset("Orchard")), false, true)] {
      var theme = base
      theme.appearance = dark ? .dark : .light
      _ = try draw(MockWindow(theme: theme, showsPicker: picker), name: name, palette: palette(theme), dark: dark)
    }
    // The bold end: the wave at full, where the colour owns the window more.
    for (name, preset, dark, picker) in [("window-mandarin-full-light", "Mandarin", false, false),
                                         ("window-sunrise-full-light-picker", "Sunrise", false, true),
                                         ("window-sky-full-light", "Sky", false, false),
                                         ("window-dusk-full-dark", "Dusk", true, false),
                                         ("window-sunrise-full-dark-picker", "Sunrise", true, true)] {
      var theme = CustomTheme.default.taking(Self.preset(preset))
      theme.intensity = 1
      theme.appearance = dark ? .dark : .light
      _ = try draw(MockWindow(theme: theme, showsPicker: picker), name: name, palette: palette(theme), dark: dark)
    }
    // A new page: the theme's own soft gradient fills the page too (as Arc's new tab, Dia's profile-coloured one).
    for (name, base, dark) in [("window-sunrise-newpage-light", Self.sunrise, false), ("window-aurora-newpage-dark",
                                CustomTheme.default.taking(Self.preset("Aurora")), true)] {
      var theme = base
      theme.appearance = dark ? .dark : .light
      _ = try draw(MockWindow(theme: theme, showsPicker: false, newPage: true), name: name, palette: palette(theme), dark: dark)
    }
  }

  /// Every preset, light and dark, as small windows: the rails keep them all calm.
  func testPresetSheets() throws {
    for dark in [false, true] {
      let entries: [SheetEntry] = CustomTheme.presetPages.flatMap { $0 }.map { preset in
        var theme = preset.theme
        theme.appearance = dark ? .dark : .light
        return SheetEntry(name: preset.name, theme: theme, palette: palette(theme))
      }
      _ = try draw(Sheet(entries: entries, labelled: true), name: dark ? "presets-dark" : "presets-light", palette: palette(.default), dark: dark)
      // The same presets with the wave at full.
      let full: [SheetEntry] = entries.map { entry in
        var theme = entry.theme
        theme.intensity = 1
        return SheetEntry(name: entry.name, theme: theme, palette: palette(theme))
      }
      _ = try draw(Sheet(entries: full, labelled: true), name: dark ? "presets-full-dark" : "presets-full-light", palette: palette(.default), dark: dark)
    }
  }

  /// Random dots, intensities and grain (fixed seed): what a user dragging anywhere gets.
  func testRandomPicksSheet() throws {
    var seed: UInt64 = 42
    func next() -> Double {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(seed >> 11) / Double(1 << 53)
    }
    var entries: [SheetEntry] = []
    for index in 0..<18 {
      let count = 1 + Int(next() * 3)
      let dots = (0..<count).map { _ in CustomTheme.Dot(hue: next() * 360, chroma: next()) }
      let theme = CustomTheme(dots: dots, intensity: next(), grain: next() * 0.6, appearance: index % 2 == 0 ? .light : .dark)
      entries.append(SheetEntry(name: "\(index + 1)", theme: theme, palette: palette(theme)))
    }
    _ = try draw(Sheet(entries: entries, labelled: false), name: "random-picks", palette: palette(.default), dark: false)
  }

  // MARK: Drawing

  private static let renderDirectory: URL? = {
    let env = ProcessInfo.processInfo.environment
    let dir: URL
    if let path = env["DEW_THEME_RENDER_DIR"] {
      dir = URL(fileURLWithPath: path)
    } else if env["DEW_THEME_RENDER"] != nil || FileManager.default.fileExists(atPath: "/tmp/dew-theme-render") {
      dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dew-theme-render")
    } else {
      return nil
    }
    print("THEME_RENDER_DIR=\(dir.path)")
    return dir
  }()

  private func draw(_ view: some View, name: String, palette: Palette, dark: Bool) throws -> NSBitmapImageRep {
    let root = view
      .environment(palette)
      .environment(\.colorScheme, dark ? .dark : .light)
    let host = NSHostingView(rootView: root)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), name)
    host.cacheDisplay(in: host.bounds, to: rep)
    if let dir = Self.renderDirectory {
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
    }
    return rep
  }
}

/// The picker on a stand-in for its glass panel (glass doesn't draw off-screen): the theme's frame colour, nearly opaque,
/// with a light rim.
private struct PickerCard: View {
  let theme: CustomTheme
  @State private var bound: CustomTheme

  init(theme: CustomTheme) {
    self.theme = theme
    _bound = State(initialValue: theme)
  }

  var body: some View {
    ThemePickerView(theme: $bound)
      .background { PanelStandIn() }
      .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
  }
}

private struct PanelStandIn: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    ZStack {
      ThemeFrameFill()
      (colorScheme == .dark ? Color.black : Color.white).opacity(colorScheme == .dark ? 0.12 : 0.35)
    }
    .overlay { shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.6), lineWidth: 1) }
  }
}

/// A Dew window in the theme, drawn simply: the frame (`ThemeFrameFill`), the sidebar's rows on it, the page card, and
/// optionally the picker at the bottom-left.
private struct MockWindow: View {
  let theme: CustomTheme
  let showsPicker: Bool
  var newPage = false
  var scale: CGFloat = 1
  @Environment(\.colorScheme) private var colorScheme
  @Environment(Palette.self) private var palette

  static let size = CGSize(width: 1040, height: 680)

  var body: some View {
    let dark = colorScheme == .dark
    ZStack(alignment: .topLeading) {
      ThemeFrameFill()
      sidebar(dark: dark)
      page(dark: dark)
        .padding(.leading, 236)
        .padding(.top, 8)
        .padding([.trailing, .bottom], 8)
      if showsPicker {
        PickerCard(theme: theme)
          .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
          .padding(14)
          .frame(width: Self.size.width, height: Self.size.height, alignment: .bottomLeading)
      }
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .scaleEffect(scale, anchor: .topLeading)
    .frame(width: Self.size.width * scale, height: Self.size.height * scale, alignment: .topLeading)
  }

  private func sidebar(dark: Bool) -> some View {
    let ink = Color.primary
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 7) {
        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 12, height: 12) }
      }
      .padding(.bottom, 14)
      HStack(spacing: 8) {
        ForEach(0..<4, id: \.self) { _ in
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ink.opacity(0.07)).frame(width: 46, height: 40)
        }
      }
      .padding(.bottom, 10)
      Text("Today").font(.system(size: 11, weight: .semibold)).foregroundStyle(ink.opacity(0.45))
      ForEach(Array(["Inbox", "Design review", "Dew roadmap", "Recipes", "Flights to Lisbon", "Notes"].enumerated()), id: \.offset) { index, title in
        HStack(spacing: 9) {
          RoundedRectangle(cornerRadius: 4).fill(ink.opacity(0.18)).frame(width: 16, height: 16)
          Text(title).font(.system(size: 13)).foregroundStyle(ink.opacity(0.85))
          Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background {
          if index == 1 {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.accent.opacity(dark ? 0.28 : 0.2))
          }
        }
      }
      Spacer()
    }
    .padding(.horizontal, 14)
    .padding(.top, 16)
    .frame(width: 228, height: Self.size.height, alignment: .topLeading)
  }

  @ViewBuilder private func page(dark: Bool) -> some View {
    if newPage {
      let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
      let look = theme.newPageLook(dark: dark)
      LinearGradient(stops: look.stops.map { .init(color: Color(rgba: $0.color), location: $0.location) },
                     startPoint: UnitPoint(x: 0.33, y: 0), endPoint: UnitPoint(x: 0.67, y: 1))
        .overlay(alignment: .top) {
          Capsule().fill(Color.primary.opacity(dark ? 0.1 : 0.07)).frame(width: 380, height: 40).padding(.top, 180)
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    } else {
      article(dark: dark)
    }
  }

  private func article(dark: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    return VStack(alignment: .leading, spacing: 14) {
      RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)).frame(height: 30)
      Text("Design review").font(.system(size: 24, weight: .bold))
      ForEach(0..<6, id: \.self) { line in
        RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1)).frame(width: line % 3 == 2 ? 360 : 620, height: 10)
      }
      HStack(spacing: 10) {
        Capsule().fill(palette.accent).frame(width: 110, height: 30)
        Capsule().strokeBorder(Color.primary.opacity(0.15)).frame(width: 90, height: 30)
      }
      Spacer()
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(shape.fill(dark ? Color(white: 0.11) : Color.white))
    .clipShape(shape)
    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
  }
}

private struct SheetEntry {
  let name: String
  let theme: CustomTheme
  let palette: Palette
}

/// Small windows, 6 to a row, each in its own theme and appearance.
private struct Sheet: View {
  let entries: [SheetEntry]
  let labelled: Bool

  var body: some View {
    let rows = stride(from: 0, to: entries.count, by: 6).map { Array(entries[$0..<min(entries.count, $0 + 6)]) }
    VStack(alignment: .leading, spacing: 12) {
      ForEach(rows.indices, id: \.self) { row in
        HStack(alignment: .top, spacing: 10) {
          ForEach(rows[row].indices, id: \.self) { column in
            let entry = rows[row][column]
            VStack(alignment: .leading, spacing: 4) {
              MockWindow(theme: entry.theme, showsPicker: false, scale: 0.3)
              if labelled { Text(entry.name).font(.system(size: 11, weight: .medium)) }
            }
            .environment(entry.palette)
            .environment(\.colorScheme, entry.theme.appearance == .dark ? .dark : .light)
          }
        }
      }
    }
    .padding(12)
    .background(Color(white: 0.5))
  }
}
