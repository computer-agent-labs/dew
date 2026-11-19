import AppKit
import SwiftUI

/// The theme picker (Arc's, 2026-11-09), on
/// Magic's HSLuv rails (`CustomTheme`): ◐ ☀️ 🌙 on top, a canvas of colour dots to drag (the big one is the main colour
/// and the accent; − and + take dots away and add them, up to three for a gradient), a row of presets, and at the
/// bottom the intensity wave and the grain knob. Everything applies as it moves; the caller shows it on glass over the
/// window, so the window is the preview.
///
/// A drag (a dot, the wave, the dial) saves the theme about once a display frame, its last value as soon as it lets
/// go: each save rebuilds the whole palette and the window, and a trackpad sends more moves than the screen shows.
/// The picker itself follows every move (`draft`). `DEW_THEME_WRITE_EVERY_EVENT=1` saves
/// on every move again, as before.
public struct ThemePickerView: View {
  /// The saved theme (the caller's; writing it repaints the window).
  @Binding var theme: CustomTheme
  @Environment(\.colorScheme) private var colorScheme
  @State private var presetPage: Int
  /// The dot being dragged (it grows a little), nil when none.
  @State private var dragging: Int?
  /// A drag's newest theme while it waits for the next frame's save; nil when the saved theme is the newest.
  @State private var draft: CustomTheme?
  @State private var writes = FrameWriteCoalescer<CustomTheme>()

  static let writeEveryEvent = ProcessInfo.processInfo.environment["DEW_THEME_WRITE_EVERY_EVENT"] == "1"

  public static let width: CGFloat = 300
  /// What the picker (and Settings' Theme row) says in an incognito workspace, in place of its controls. The picker's
  /// card puts each sentence in its own paragraph; elsewhere it's one line.
  public static let incognitoMessageParts = ["Incognito has its own look.", "Switch to another workspace to change your theme."]
  public static let incognitoMessage = incognitoMessageParts.joined(separator: " ")
  static let canvasSize = CGSize(width: 272, height: 272)

  /// Its own margins, for the glass it sits on; setup's Look draws its glass round a scaled-down picker without them.
  let padded: Bool

  public init(theme: Binding<CustomTheme>, padded: Bool = true) {
    _theme = theme
    self.padded = padded
    _presetPage = State(initialValue: CustomTheme.presetPage(for: theme.wrappedValue))
  }

  public var body: some View {
    VStack(spacing: 12) {
      AppearanceSwitch(appearance: Binding(get: { shown.appearance }, set: { value in change { $0.appearance = value } }))
      canvas
      presets
      HStack(spacing: 14) {
        IntensityWave(value: Binding(get: { shown.intensity }, set: { value in dragStep { $0.intensity = value } }),
                      accent: accentInk, ended: endDrag)
        GrainKnob(value: Binding(get: { shown.grain }, set: { value in dragStep { $0.grain = value } }),
                  accent: accentInk, ended: endDrag)
      }
      .frame(height: GrainKnob.size)
    }
    .padding(.horizontal, padded ? 14 : 0)
    .padding(.vertical, padded ? 12 : 0)
    .frame(width: padded ? Self.width : Self.canvasSize.width)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("themePicker")
    // Put away mid-drag (Esc, the window closing): a step still waiting is saved, not lost with the picker.
    .onDisappear { endDrag() }
  }

  private var dark: Bool { colorScheme == .dark }

  /// What the picker shows: a drag's newest step, else the saved theme.
  private var shown: CustomTheme { draft ?? theme }

  /// A drag's step: shown at once, saved now or at the next frame (the newest step wins).
  private func dragStep(_ edit: (inout CustomTheme) -> Void) {
    var next = shown
    edit(&next)
    guard !Self.writeEveryEvent else { theme = next; return }
    draft = next
    writes.submit(next) { value in
      theme = value
      draft = nil
    }
  }

  /// The drag let go: its last step is saved now.
  private func endDrag() {
    writes.flush()
    draft = nil
  }

  /// A one-off change (a click, a preset, + or −, the appearance): saved now, over any step still waiting.
  private func change(_ edit: (inout CustomTheme) -> Void) {
    var next = shown
    edit(&next)
    writes.cancel()
    draft = nil
    theme = next
  }

  /// The main dot's accent, or the ink when it's near grey.
  private var accentInk: Color {
    shown.accent(dark: dark).map { Color(rgba: $0) } ?? Color.primary.opacity(0.75)
  }

  // MARK: Canvas

  private var canvas: some View {
    let size = Self.canvasSize
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return ZStack(alignment: .topLeading) {
      shape.fill(Color.primary.opacity(dark ? 0.06 : 0.04))
      // Arc's fine mesh of specks over the whole canvas, and on every second node inside the colour disc a slightly
      // bigger speck tinted by the colour it would pick there (every node coloured read as an LED wall).
      Canvas { context, size in
        let step: CGFloat = 7
        let radius = CustomTheme.pickerRadius(in: size)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ink = Color.primary.opacity(dark ? 0.06 : 0.08)
        var row = 0
        var y = step / 2 + 1
        while y < size.height {
          var column = 0
          var x = step / 2 + 1
          while x < size.width {
            let point = CGPoint(x: x, y: y)
            let distance = hypot(point.x - center.x, point.y - center.y)
            // The tint fades out over 14 pt past the disc, and stays off the band behind − and +.
            // The disc's specks fade only over its outer 8 % and stay at least 55 % inside it, so the rim keeps the most
            // colourful hues; off the band behind − and +.
            let edgeFade = max(0, min(1, (radius * 1.02 - distance) / (radius * 0.1)))
            let tint = y > size.height - 30 ? 0 : distance <= radius ? max(0.55, edgeFade) : edgeFade
            if tint > 0, row % 2 == 0, column % 2 == 0 {
              let dot = CustomTheme.dot(at: point, in: size)
              let rgba = CustomTheme.swatch(dot)
              let speck = CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6)
              // The neon corner (magenta, lime) a little quieter, as the accents are.
              let quiet = 1 - 0.3 * CustomTheme.neonRisk(hue: dot.hue)
              context.fill(Path(ellipseIn: speck), with: .color(Color(rgba: rgba).opacity((dark ? 0.6 : 0.75) * tint * quiet)))
            } else {
              let speck = CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2)
              context.fill(Path(ellipseIn: speck), with: .color(ink))
            }
            x += step
            column += 1
          }
          y += step
          row += 1
        }
      }
      .frame(width: size.width, height: size.height)
      .contentShape(shape)
      // Clicking or dragging on the canvas moves the main dot there.
      // Pointer action: theme-drag
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
        .onChanged { value in move(0, to: value.location) }
        .onEnded { _ in
          dragging = nil
          endDrag()
        })
      .accessibilityIdentifier("themePicker.canvas")
      .e2eFrame("themePicker.canvas")

      ForEach(Array(shown.dots.enumerated()).reversed(), id: \.offset) { index, dot in
        dotView(index: index, dot: dot)
          .position(CustomTheme.point(of: dot, in: size))
          // Pointer action: theme-drag
          .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
            .onChanged { value in move(index, to: value.location) }
            .onEnded { _ in
              dragging = nil
              endDrag()
            })
      }

      addRemove
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .padding(.bottom, 6)
    }
    .frame(width: size.width, height: size.height)
    .coordinateSpace(name: Self.canvasSpace)
    .clipShape(shape)
  }

  private static let canvasSpace = "themePicker.canvas"

  private func move(_ index: Int, to location: CGPoint) {
    guard shown.dots.indices.contains(index) else { return }
    if dragging != index { dragging = index }
    let dot = CustomTheme.dot(at: location, in: Self.canvasSize)
    dragStep { $0.dots[index] = dot }
  }

  private func dotView(index: Int, dot: CustomTheme.Dot) -> some View {
    let diameter: CGFloat = (index == 0 ? 33 : 20) * (dragging == index ? 1.12 : 1)
    return Circle()
      .fill(Color(rgba: CustomTheme.swatch(dot)))
      .overlay { Circle().strokeBorder(Color.white, lineWidth: index == 0 ? 3.5 : 3) }
      .frame(width: diameter, height: diameter)
      .shadow(color: .black.opacity(0.22), radius: 4, y: 1.5)
      .contentShape(Circle().inset(by: -6))
      .animation(Motion.scaled(.spring(response: 0.25, dampingFraction: 0.7)), value: dragging == index)
      .accessibilityElement()
      .accessibilityLabel(index == 0 ? "Main colour" : "Colour \(index + 1)")
      .accessibilityIdentifier("themePicker.dot.\(index)")
  }

  private var addRemove: some View {
    HStack(spacing: 26) {
      CanvasButton(symbol: "minus", enabled: shown.dots.count > 1, id: "themePicker.remove") {
        change { $0.dots.removeLast() }
        if !shown.isGradient { presetPage = 0 }
      }
      CanvasButton(symbol: "plus", enabled: shown.dots.count < CustomTheme.maxDots, id: "themePicker.add") {
        change { $0.dots.append($0.nextDot()) }
        presetPage = 1
      }
    }
  }

  // MARK: Presets

  private var presets: some View {
    let pages = CustomTheme.presetPages
    return HStack(spacing: 0) {
      PageArrow(symbol: "chevron.left", enabled: presetPage > 0, id: "themePicker.presets.back") { presetPage -= 1 }
      HStack(spacing: 3) {
        ForEach(pages[presetPage]) { preset in
          PresetSwatch(preset: preset, selected: shown.uses(preset), dark: dark) {
            change { $0 = $0.taking(preset) }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          }
        }
      }
      .frame(maxWidth: .infinity)
      PageArrow(symbol: "chevron.right", enabled: presetPage < pages.count - 1, id: "themePicker.presets.next") { presetPage += 1 }
    }
    .frame(width: Self.canvasSize.width, height: 30)
  }
}

// MARK: - Parts

/// ◐ Auto, ☀️ Light, 🌙 Dark, as three icon buttons; the picked one sits in a soft chip. Auto is macOS's half-filled
/// circle, not Arc's sparkles: in Dew sparkles mean AI (2026-11-10).
private struct AppearanceSwitch: View {
  @Binding var appearance: CustomTheme.Appearance

  var body: some View {
    HStack(spacing: 6) {
      ForEach(CustomTheme.Appearance.allCases, id: \.self) { option in
        let on = appearance == option
        Button { appearance = option } label: {
          Image(systemName: Self.symbol(option))
            .font(.system(size: 15, weight: .medium))
            .frame(width: 18, height: 18)
            .foregroundStyle(Color.primary.opacity(on ? 0.9 : 0.45))
            .frame(width: 36, height: 28)
            .background {
              RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .dewToolTip([DewToolTip(option.title)])
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("themePicker.appearance.\(option.rawValue)")
        .e2eFrame("themePicker.appearance.\(option.rawValue)")
      }
    }
  }

  static func symbol(_ appearance: CustomTheme.Appearance) -> String {
    switch appearance {
    case .auto: return "circle.lefthalf.filled"
    case .light: return "sun.max"
    case .dark: return "moon.stars"
    }
  }
}

/// − and + on the canvas's bottom edge.
private struct CanvasButton: View {
  let symbol: String
  let enabled: Bool
  let id: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.primary.opacity(enabled ? 0.8 : 0.3))
        .frame(width: 28, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .disabled(!enabled)
    .dewToolTip([DewToolTip(symbol == "plus" ? "Add a colour" : "Remove a colour")])
    .accessibilityLabel(symbol == "plus" ? "Add a colour" : "Remove a colour")
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

private struct PageArrow: View {
  let symbol: String
  let enabled: Bool
  let id: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color.primary.opacity(enabled ? 0.5 : 0.25))
        .frame(width: 20, height: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .disabled(!enabled)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

/// A preset as a small disc of its colours (a gradient preset's run diagonally), ringed when it's the theme's.
private struct PresetSwatch: View {
  let preset: CustomTheme.Preset
  let selected: Bool
  let dark: Bool
  let action: () -> Void

  var body: some View {
    let colors = preset.theme.dots.map { Color(rgba: CustomTheme.swatch($0)) }
    Button(action: action) {
      Circle()
        .fill(LinearGradient(colors: colors.count > 1 ? colors : colors + colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay { Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5) }
        .frame(width: 22, height: 22)
        // The picked one's ring stands clear of the disc: a 2.5 pt gap, then a thin ring (it sat on the disc's edge as a
        // thick grey rim; 2026-11-09). Whole points only: a half-point inset is rounded on a 1× screen, which
        // put the disc half a point off the ring's centre.
        .padding(4)
        .overlay { Circle().strokeBorder(Color.primary.opacity(selected ? 0.7 : 0), lineWidth: 1.5) }
        .contentShape(Circle())
    }
    .buttonStyle(.dewPlain)
    .dewToolTip([DewToolTip(preset.name)])
    .accessibilityLabel(preset.name)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("themePicker.preset.\(preset.name)")
    .e2eFrame("themePicker.preset.\(preset.name)")
  }
}

/// Intensity: one continuous line across the track that is flat at 0 and becomes a wave as the intensity goes up, the
/// whole line at once. Left of the white pill it's in the accent.
private struct IntensityWave: View {
  @Binding var value: Double
  let accent: Color
  /// The drag let go.
  let ended: () -> Void
  @State private var lastTick = -1

  /// The wave's height at full intensity, and how many humps fit across the whole track (Arc's five chunky ones).
  static let fullAmplitude: CGFloat = 10
  static let humps: CGFloat = 5
  static let lineInset: CGFloat = 12

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let mid = proxy.size.height / 2
      let inset: CGFloat = 9
      let x = inset + CGFloat(value) * (width - 2 * inset)
      let style = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.06)).frame(height: 28)
        wave(trackWidth: width, mid: mid)
          .stroke(Color.primary.opacity(0.3), style: style)
        wave(trackWidth: width, mid: mid)
          .stroke(accent.opacity(0.95), style: style)
          .mask(alignment: .leading) { Rectangle().frame(width: x) }
        Capsule()
          .fill(Color.white)
          .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
          .frame(width: 18, height: 34)
          .position(x: x, y: mid)
      }
      .frame(height: proxy.size.height)
      .contentShape(Rectangle())
      // Pointer action: theme-drag
      .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
        let new = Double((drag.location.x - inset) / max(1, width - 2 * inset))
        value = min(1, max(0, new))
        let tick = Int(value * 10)
        if tick != lastTick {
          lastTick = tick
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
      }
      .onEnded { _ in ended() })
    }
    .accessibilityElement()
    .accessibilityLabel("Intensity")
    .accessibilityValue("\(Int((value * 100).rounded())) %")
    .accessibilityAdjustableAction { direction in
      value = min(1, max(0, value + (direction == .increment ? 0.1 : -0.1)))
    }
    .accessibilityIdentifier("themePicker.intensity")
    .dewToolTip([DewToolTip("Intensity")])
  }

  /// The line from end to end: its humps stay put (a fixed wavelength over the track) and all of them grow with the
  /// intensity, flat at 0 and `fullAmplitude` at 1.
  private func wave(trackWidth: CGFloat, mid: CGFloat) -> Path {
    Path { path in
      let left = Self.lineInset, right = trackWidth - Self.lineInset
      guard right > left else { return }
      let wavelength = (right - left) / Self.humps
      let amplitude = Self.fullAmplitude * CGFloat(value)
      var x = left
      path.move(to: CGPoint(x: x, y: mid))
      while x < right {
        x = min(right, x + 1)
        path.addLine(to: CGPoint(x: x, y: mid - amplitude * sin(2 * .pi * (x - left) / wavelength)))
      }
    }
  }
}

/// Grain: a dial in a ring of 11 specks, off and 1 to 10 (bigger, fewer stops). It turns like a
/// real dial: dragging round it moves it by how far you turn, it clicks from stop to stop, and it stops dead at 0 and
/// at 10 instead of jumping across the gap at the bottom. Its face is grainy, with a white pointer.
private struct GrainKnob: View {
  @Binding var value: Double
  let accent: Color
  /// The drag let go.
  let ended: () -> Void
  /// Where the dial is while it turns, between stops (0…1); nil when it isn't being dragged.
  @State private var turn: Double?
  /// The pointer's angle at the drag's previous point, in degrees clockwise from the top.
  @State private var lastAngle: Double?

  /// Stops above off: the dial has `stops + 1` positions, 0 (no grain) to `stops`.
  static let stops = 10
  static let size: CGFloat = 62
  static let ringRadius: CGFloat = 25

  /// The stop the value sits on (a value saved between stops shows on the nearest).
  private var stop: Int { Int((value * Double(Self.stops)).rounded()) }

  var body: some View {
    ZStack {
      ForEach(0...Self.stops, id: \.self) { step in
        let angle = Self.angle(for: Double(step) / Double(Self.stops))
        let lit = step > 0 && step <= stop
        let isCurrent = lit && step == stop
        Circle()
          .fill(lit ? accent : Color.primary.opacity(0.25))
          .frame(width: isCurrent ? 6 : 4, height: isCurrent ? 6 : 4)
          .offset(x: CGFloat(sin(angle)) * Self.ringRadius, y: -CGFloat(cos(angle)) * Self.ringRadius)
      }
      ZStack {
        Circle()
          .fill(Color.primary.opacity(0.08))
          .overlay { ThemeGrain().opacity(0.2 + 0.4 * value).clipShape(Circle()) }
          // A faint inner shadow: a face you could turn.
          .overlay { Circle().stroke(Color.black.opacity(0.1), lineWidth: 2).blur(radius: 1).offset(y: 0.5).clipShape(Circle()) }
          .overlay { Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
        // The pointer, on the face's rim, turned to the stop.
        Capsule()
          .fill(Color.white)
          .overlay { Capsule().strokeBorder(Color.black.opacity(0.25), lineWidth: 1) }
          .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
          .frame(width: 5, height: 12)
          .offset(y: -9)
          .rotationEffect(.radians(Self.angle(for: Double(stop) / Double(Self.stops))))
      }
      .frame(width: 36, height: 36)
    }
    .frame(width: Self.size, height: Self.size)
    .contentShape(Circle())
    // Pointer action: theme-drag
    .gesture(DragGesture(minimumDistance: 0)
      .onChanged { drag in
        let dx = Double(drag.location.x - Self.size / 2), dy = Double(drag.location.y - Self.size / 2)
        // Near the centre the angle swings wildly: ignore those points, and pick up again from the next one outside.
        guard dx * dx + dy * dy > 36 else { lastAngle = nil; return }
        let angle = atan2(dx, -dy) * 180 / .pi
        defer { lastAngle = angle }
        let start = turn ?? value
        guard let last = lastAngle else { turn = start; return }
        // How far it turned since the last point, the short way round, so crossing the gap at the bottom is a small
        // turn and never a jump from 10 to 0. The dial stops at both ends; turning back moves it again at once.
        var delta = angle - last
        if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
        let position = min(1, max(0, start + delta / 270))
        turn = position
        let snapped = (position * Double(Self.stops)).rounded() / Double(Self.stops)
        if snapped != value {
          value = snapped
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
      }
      .onEnded { _ in
        turn = nil
        lastAngle = nil
        ended()
      })
    .accessibilityElement()
    .accessibilityLabel("Grain")
    .accessibilityValue("\(stop) of \(Self.stops)")
    .accessibilityAdjustableAction { direction in
      let next = min(Self.stops, max(0, stop + (direction == .increment ? 1 : -1)))
      value = Double(next) / Double(Self.stops)
    }
    .accessibilityIdentifier("themePicker.grain")
    .dewToolTip("Grain")
  }

  /// Radians clockwise from the top for a dial value 0…1 (−135° … 135°, the gap at the bottom).
  static func angle(for value: Double) -> Double { (value * 270 - 135) * .pi / 180 }
}

// MARK: - Once a frame

/// Saves a stream of values about once a display frame: a value that comes most of a frame (¾) or more after the last
/// save is saved at once; one that comes sooner waits for the next frame, where only the newest waiting value is
/// saved. `flush` saves the waiting value now (a drag let go), `cancel` drops it (a one-off change took over).
@MainActor
final class FrameWriteCoalescer<Value> {
  typealias Schedule = @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void

  private let now: @MainActor () -> TimeInterval
  private let frameInterval: @MainActor () -> TimeInterval
  private let schedule: Schedule
  /// When the last save ran.
  private var lastWrite = -TimeInterval.infinity
  /// The frame the last save was meant for (a late timer's save still counts from its own frame), what the next
  /// scheduled save is timed from.
  private var lastSlot = -TimeInterval.infinity
  private var pending: (value: Value, write: (Value) -> Void)?
  /// Bumped when a scheduled save is no longer wanted (flushed or cancelled first).
  private var generation = 0
  private var scheduled = false

  init(now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
       frameInterval: @escaping @MainActor () -> TimeInterval = { FrameWriteCoalescer.displayFrameInterval() },
       schedule: @escaping Schedule = { FrameWriteCoalescer.mainQueueSchedule($0, $1) }) {
    self.now = now
    self.frameInterval = frameInterval
    self.schedule = schedule
  }

  /// Whether a value waits for the next frame (for the tests).
  var isWaiting: Bool { pending != nil }

  /// Saves `value` with `write` now, or keeps it for the next frame.
  func submit(_ value: Value, write: @escaping (Value) -> Void) {
    let time = now()
    let interval = frameInterval()
    // A little under a frame counts as a frame: moves come about once a frame, a hair early or late.
    if !scheduled, time - lastWrite >= 0.75 * interval {
      pending = nil
      lastWrite = time
      lastSlot = time
      write(value)
      return
    }
    pending = (value, write)
    if !scheduled {
      scheduled = true
      let wanted = generation
      schedule(max(0, lastSlot + interval - time)) { [weak self] in
        guard let self, self.generation == wanted else { return }
        self.scheduled = false
        // The next one is timed from the frame this one was meant for, not from when the timer got to run (it runs
        // late while the window repaints): else every wait would add the lateness and a long drag would save less
        // than once a frame. A move right after it still waits (`lastWrite` is when it ran).
        self.writePending(slot: max(self.lastSlot + interval, self.now() - interval))
      }
    }
  }

  /// Saves the waiting value now, if there is one.
  func flush() {
    dropScheduled()
    writePending()
  }

  /// Drops the waiting value unsaved.
  func cancel() {
    dropScheduled()
    pending = nil
  }

  private func dropScheduled() {
    generation += 1
    scheduled = false
  }

  private func writePending(slot: TimeInterval? = nil) {
    guard let pending else { return }
    self.pending = nil
    lastWrite = now()
    lastSlot = slot ?? lastWrite
    pending.write(pending.value)
  }

  /// One frame of the main screen (the key window's), 1/60 s when there's none.
  static func displayFrameInterval() -> TimeInterval {
    1 / Double(max(1, NSScreen.main?.maximumFramesPerSecond ?? 60))
  }

  static func mainQueueSchedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
  }
}
