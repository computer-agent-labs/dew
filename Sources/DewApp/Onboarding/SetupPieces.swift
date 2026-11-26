import AppKit
import DewCore
import SwiftUI

// The parts of the setup's steps: the sign-in's card, with the step on the
// left (its header, title, content, then the actions at the bottom) and the app as glass on the right. The look is the
// sign-in card's (`SignInCard.swift`): its glass, type, colours and button style.

/// The setup's colours beyond the card's: the accent and what sits on it, the glass fills' ink and paper.
enum SetupColors {
  /// The AI symbols: the spark's fig, its light value in both appearances as grape was (the setup's picture of Lazy Search
  /// draws its own light or dark theme, whatever the app's is).
  static let fig = SignInCardColors.fig
  /// A badge's, a radio's, a check's, a switch's and the current step's fill; the picked card's ring.
  static let accent = SignInCardColors.accent
  /// A badge's symbol, a radio's and a check's tick.
  static let onAccent = SignInCardColors.onAccent
  /// The card's static backgrounds (`Palette`), for glass filled like the frame.
  static let paper = BrandColor.zero.color(dark: false)
  static let ink = BrandColor.zero.color(dark: true)
}

/// The setup's sizes.
enum SetupMetrics {
  /// The card (the window).
  static let cardSize = Metrics.signInWindowSize
  static let columnWidth = SignInCardMetrics.columnWidth
  /// The room kept under the main action for a quiet one, so the main action sits in one place on every step.
  static let secondaryRoom: CGFloat = 34
}

/// Back, then the steps as dots (the current one a short mandarin bar), where the sign-in has its logo.
struct SetupStepHeader: View {
  let step: Int
  let count: Int
  var canGoBack = true
  /// No way back once a step is done (a finished import): the dots stay, the chevron goes.
  var showsBack = true
  var idPrefix = "setup"
  let back: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      // Without a way back the chevron goes and the dots sit on the title's edge.
      if showsBack {
      Button { if !SetupPress.isRepeatClick { back() } } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 26, height: 26)
          .background { Circle().fill(Color.primary.opacity(0.06)) }
          .contentShape(Circle())
      }
      .buttonStyle(SignInPressStyle())
      .disabled(!canGoBack)
      .accessibilityLabel(Text("Back"))
      .e2eFrame("\(idPrefix).back")
      }
      HStack(spacing: 5) {
        ForEach(1...max(1, count), id: \.self) { index in
          Capsule()
            .fill(index == step ? SetupColors.accent : Color.primary.opacity(index < step ? 0.35 : 0.14))
            .frame(width: index == step ? 18 : 6, height: 6)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Step \(step) of \(count)"))
      .e2eFrame("\(idPrefix).steps")
    }
    .frame(height: 26)
    .animationWrapper(.easeInOut(duration: 0.25), value: step)
    .animationWrapper(.easeInOut(duration: 0.25), value: count)
  }
}

/// A step's title (the brand font 32) and the line under it.
struct SetupTitle: View {
  let title: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(DewFont.display(32, weight: .bold)).foregroundStyle(.primary).lineLimit(1).fixedSize()
      // An empty one isn't drawn (no explainer line under a step's title unless it's needed).
      if !subtitle.isEmpty {
        Text(subtitle).font(.system(size: 13.5)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// The step's main action: flat mandarin, full width, never faded; while something runs, its progress fills it
/// from the left.
struct SetupPrimaryButton: View {
  let title: String
  var icon: String?
  /// 0…1 while it runs.
  var progress: Double?
  var disabled = false
  var id = "setup.primary"
  let action: () -> Void

  var body: some View {
    Button { if !SetupPress.isRepeatClick { action() } } label: {
      HStack(spacing: 7) {
        Text(title)
        if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(alignment: .leading) {
        if let progress {
          GeometryReader { proxy in
            Rectangle().fill(.white.opacity(0.22)).frame(width: proxy.size.width * min(1, max(0, progress)))
          }
          .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
          .animationWrapper(.easeOut(duration: 0.3), value: progress)
        }
      }
    }
    .buttonStyle(SignInCardButtonStyle(.action))
    .keyboardShortcut(.defaultAction)
    .disabled(disabled)
    .opacity(disabled ? 0.55 : 1)
    .allowsHitTesting(progress == nil && !disabled)
    .e2eFrame(id)
  }
}

/// A quiet action under the main one ("Start fresh", "Not now").
struct SetupSecondaryButton: View {
  let title: String
  var id = "setup.secondary"
  var disabled = false
  let action: () -> Void

  var body: some View {
    Button(title) { if !SetupPress.isRepeatClick { action() } }
      .buttonStyle(SignInCardButtonStyle(.quiet))
      .disabled(disabled)
      .e2eFrame(id)
  }
}

/// The left column of a step: the header, the title, the content, then the actions at the bottom, the main one always
/// in the same place (the quiet one's room is kept when there's none).
struct SetupColumn<Content: View>: View {
  let header: SetupStepHeader
  let title: String
  let subtitle: String
  let primary: SetupPrimaryButton
  var secondary: SetupSecondaryButton?
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.padding(.top, 26)
      SetupTitle(title: title, subtitle: subtitle).padding(.top, 22)
      content.padding(.top, 16)
      Spacer(minLength: 10)
      primary
      if let secondary { secondary.padding(.top, 4) } else { Color.clear.frame(height: SetupMetrics.secondaryRoom) }
    }
    .frame(width: SetupMetrics.columnWidth)
    .padding(.horizontal, 34)
    .padding(.top, 30)
    .padding(.bottom, 24)
  }
}

/// A step's card: its column on the left, the app (or the member card) on the right, on the window's glass.
struct SetupCard<Column: View, Right: View>: View {
  let cornerRadius: CGFloat
  @ViewBuilder let column: Column
  @ViewBuilder let right: Right

  var body: some View {
    HStack(spacing: 0) {
      column
      right.padding(20)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      SignInGlass(cornerRadius: cornerRadius)
        .environment(\.maxGlassOverDesktop, true)   // the setup card is the window, right on the desktop
        .overlay {
          // Neutral: the desktop's colour frosted out of the card. `-setupGlass tinted` shows the old look to compare.
          if SetupGlassLook.neutral { SetupNeutralFrost(cornerRadius: cornerRadius) }
        }
    }
  }
}

/// Which glass the setup and sign-in cards have: neutral (the pick, 2026-11-19), or the desktop's colour through
/// it with `-setupGlass tinted`, to compare.
enum SetupGlassLook {
  static let neutral = UserDefaults.standard.string(forKey: "setupGlass") != "tinted"
}

/// The neutral glass: the card's own paper or ink over its glass, so only a breath of the desktop shows, as the intro's
/// card is over its sheet. The rim stays the glass's.
struct SetupNeutralFrost: View {
  let cornerRadius: CGFloat
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      .fill(dark ? Color(white: 0.13) : Color(white: 0.97))
      .opacity(dark ? 0.86 : 0.82)
      .allowsHitTesting(false)
  }
}

/// A choice's card: faint glass when not picked, raised with the mandarin ring when picked.
struct SetupSelectableCard: View {
  let selected: Bool
  var cornerRadius: CGFloat = 12
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if selected {
      PreviewEmbossed(fill: dark ? .white.opacity(0.13) : .white.opacity(0.85), cornerRadius: cornerRadius)
        .overlay { if dark { shape.fill(SetupColors.accent.opacity(0.1)) } }
        .overlay { shape.strokeBorder(SetupColors.accent, lineWidth: 1.5) }
    } else {
      // White at 55 % with a hairline in light, so it holds on the glass; 8 % with a white one in dark.
      shape.fill(dark ? Color.white.opacity(0.08) : Color.white.opacity(0.55))
        .overlay { shape.strokeBorder(dark ? Color.white.opacity(0.1) : Color.black.opacity(0.07), lineWidth: 0.5) }
    }
  }
}

/// A row to pick in the column (the browsers): its icon, a bold line and a plain one, then a radio or a chevron.
struct SetupChoiceRow<Leading: View, Trailing: View>: View {
  var selected = false
  let title: String
  var detail: String?
  @ViewBuilder let leading: Leading
  @ViewBuilder let trailing: Trailing

  var body: some View {
    HStack(spacing: 11) {
      leading
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
        if let detail { Text(verbatim: detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
      }
      Spacer(minLength: 4)
      trailing
    }
    .padding(.horizontal, 10)
    .frame(height: 56)
    .background { SetupSelectableCard(selected: selected, cornerRadius: 12) }
    .contentShape(Rectangle())
  }
}

/// A mathematically centered checkmark stroke (avoids SF Symbol `"checkmark"` baseline offset inside small discs/boxes).
private struct SetupCheckmark: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.50))
    path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.425, y: rect.minY + rect.height * 0.685))
    path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.76, y: rect.minY + rect.height * 0.285))
    return path
  }
}

/// A single choice. On: a mandarin disc with an ink check; off: an empty ring.
struct SetupRadio: View {
  let on: Bool
  var size: CGFloat = 18

  var body: some View {
    ZStack {
      Circle().strokeBorder(Color.primary.opacity(on ? 0 : 0.22), lineWidth: 1.5)
      if on {
        Circle().fill(SetupColors.accent)
        SetupCheckmark()
          .stroke(SetupColors.onAccent, style: StrokeStyle(lineWidth: max(1.75, size * 0.125), lineCap: .round, lineJoin: .round))
      }
    }
    .frame(width: size, height: size)
  }
}

/// A multiple-choice tick: a rounded square, so it never reads as the rows' symbol discs.
struct SetupCheckbox: View {
  let on: Bool
  var size: CGFloat = 14

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
    ZStack {
      if on {
        shape.fill(SetupColors.accent)
        SetupCheckmark()
          .stroke(SetupColors.onAccent, style: StrokeStyle(lineWidth: max(1.65, size * 0.14), lineCap: .round, lineJoin: .round))
      } else {
        // Strong enough to hold in a dimmed row.
        shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.5)
      }
    }
    .frame(width: size, height: size)
  }
}

/// A switch: macOS's shape, on in mandarin with the white knob (as Settings' switches).
struct SetupSwitch: View {
  let on: Bool

  var body: some View {
    Capsule()
      .fill(on ? SetupColors.accent : Color.primary.opacity(0.18))
      .frame(width: 30, height: 18)
      .overlay(alignment: on ? .trailing : .leading) {
        Circle().fill(.white).frame(width: 14, height: 14).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(.horizontal, 2)
      }
      .animationWrapper(.easeInOut(duration: 0.18), value: on)
  }
}

/// A row's symbol on an 18 pt disc. Orange: the same badge marks its part of the app on the right; once it landed, a
/// green tint with a green symbol.
struct SetupRowBadge: View {
  let symbol: String
  var done = false

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 9.5, weight: .semibold))
      .foregroundStyle(done ? Color.green : SetupColors.onAccent)
      .frame(width: 18, height: 18)
      .background(Circle().fill(done ? Color.green.opacity(0.18) : SetupColors.accent))
  }
}

/// An action in a callout ("Try again", "Open Settings").
struct SetupCalloutAction: Identifiable {
  /// `link`: mandarin text, side by side with the others. A wait's one row (three links crammed in one row would
  /// wrap): `filled`, the step to take, and `tinted` beside it, as small buttons; `quiet`, grey text at the
  /// row's end, the way out.
  enum Kind { case link, filled, tinted, quiet }
  let title: String
  let id: String
  var kind = Kind.link
  let run: () -> Void
}

/// What macOS is about to ask, said before it asks (or, green, what happened; or what went wrong and what to do): a row
/// with an icon on a disc, a bold line and a plain one (it takes **bold**), and its actions under them.
struct SetupPromptCallout: View {
  let icon: String
  let title: String
  var detail: String? = nil
  /// Green once it's done (the import's result), instead of the heads-up's mandarin.
  var done = false
  var actions: [SetupCalloutAction] = []
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let tint = done ? Color.green : SetupColors.accent
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    HStack(alignment: .top, spacing: 9) {
      // On the title's line, not floating in the middle of a tall callout.
      Image(systemName: icon)
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(done ? Color.white : SetupColors.onAccent)
        .frame(width: 18, height: 18)
        .background(Circle().fill(done ? Color.green : SetupColors.accent))
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
          .frame(minHeight: 18)
        if let detail, !detail.isEmpty {
          Text(LocalizedStringKey(detail)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
        if !actions.isEmpty {
          let links = actions.allSatisfy { $0.kind == .link }
          HStack(spacing: links ? 14 : 8) {
            ForEach(actions.filter { $0.kind != .quiet }) { button($0) }
            if actions.contains(where: { $0.kind == .quiet }) {
              Spacer(minLength: 8)
              ForEach(actions.filter { $0.kind == .quiet }) { button($0) }
            }
          }
          .padding(.top, links ? 5 : 10)
        }
      }
      Spacer(minLength: 0)
    }
    // The disc and the text on the lists' columns (disc centre 19 pt in, text 37 pt in).
    .padding(.leading, 10)
    .padding(.trailing, 12)
    .padding(.vertical, 12)
    .background {
      // The list's own neutral glass, only its edge tinted: the colour is the disc's.
      shape.fill(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.55))
        .overlay { shape.strokeBorder(tint.opacity(0.35), lineWidth: 1) }
    }
  }

  @ViewBuilder private func button(_ action: SetupCalloutAction) -> some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    switch action.kind {
    case .link:
      Button(action.title) { if !SetupPress.isRepeatClick { action.run() } }
        .buttonStyle(.dewPlain)
        .font(.system(size: 12, weight: .semibold))
        // A link reads in the app's accent (deeper on light, readable), not the card's brand mandarin.
        .foregroundStyle(Color.accentMain)
        .e2eFrame("setup.callout.\(action.id)")
    case .filled, .tinted:
      let filled = action.kind == .filled
      let dark = colorScheme == .dark
      Button { if !SetupPress.isRepeatClick { action.run() } } label: {
        Text(action.title)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(filled ? SetupColors.onAccent : Color.primary)
          .lineLimit(1)
          .fixedSize()
          .padding(.horizontal, 10)
          .frame(height: 24)
          .background(shape.fill(filled ? SetupColors.accent : Color.primary.opacity(dark ? 0.12 : 0.08)))
          .contentShape(shape)
      }
      .buttonStyle(SignInPressStyle())
      .e2eFrame("setup.callout.\(action.id)")
    case .quiet:
      Button { if !SetupPress.isRepeatClick { action.run() } } label: {
        Text(action.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          .lineLimit(1).fixedSize()
          .frame(height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(SignInPressStyle())
      .e2eFrame("setup.callout.\(action.id)")
    }
  }
}

/// An app's icon (a browser, Dew). macOS 26 icons have a translucent plate (it goes grey over dark glass): a white
/// one under it, the icon's shape.
struct SetupAppIcon: View {
  let image: NSImage?
  var size: CGFloat = 28
  var fallback = "globe"
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if let image {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .frame(width: size, height: size)
        .background {
          RoundedRectangle(cornerRadius: size * 0.8 * 0.225, style: .continuous).fill(.white.opacity(colorScheme == .dark ? 0.92 : 1))
            .frame(width: size * 0.8, height: size * 0.8)
        }
        // A soft edge, so a white plate still holds on a white row.
        .shadow(color: .black.opacity(0.14), radius: size / 40 + 0.6, y: size / 60 + 0.3)
    } else {
      RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        .fill(Color.primary.opacity(0.08))
        .overlay { Image(systemName: fallback).font(.system(size: size * 0.45)).foregroundStyle(.secondary) }
        .frame(width: size, height: size)
    }
  }

  /// The app at `url`'s icon (Launch Services).
  static func image(at url: URL?) -> NSImage? {
    guard let url else { return nil }
    return NSWorkspace.shared.icon(forFile: url.path)
  }

  /// Dew's own.
  static var dew: NSImage? { NSApp.applicationIconImage }
}

/// The first three of the browsers it stands for, fanned out and overlapping in an icon's place (the "More browsers"
/// row; 2026-11-12: the 2 × 2 grid looked dull): the first in front, the next two tilted behind it.
struct SetupIconCluster: View {
  let images: [NSImage?]
  var size: CGFloat = 32

  var body: some View {
    // Sized so a tilted back icon's corner stays inside the slot: its half-diagonal reach is
    // icon/2 × (cos 9° + sin 9°) ≈ 0.332 × size, plus its 0.168 × size offset = 0.5 × size.
    let icon = size * 0.58
    // Back left, back right, then the first one in front, lower and centred.
    let slots: [(x: CGFloat, y: CGFloat, angle: Double)] = [(-0.168, -0.09, -9), (0.168, -0.09, 9), (0, 0.12, 0)]
    let order = [1, 2, 0].filter { $0 < images.count }
    ZStack {
      ForEach(order, id: \.self) { index in
        let slot = slots[index == 0 ? 2 : index - 1]
        SetupAppIcon(image: images[index], size: icon, fallback: "globe")
          .shadow(color: .black.opacity(index == 0 ? 0.22 : 0.12), radius: index == 0 ? 1.6 : 1, y: 0.8)
          .rotationEffect(.degrees(slot.angle))
          .offset(x: slot.x * size, y: slot.y * size)
      }
    }
    .frame(width: size, height: size)
  }
}

/// A list's well: faint glass with a hairline (What comes over's rows).
struct SetupListWell: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    shape.fill(dark ? Color.white.opacity(0.05) : Color.white.opacity(0.55))
      .overlay { shape.strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07), lineWidth: 0.5) }
  }
}

/// The setup's step buttons (Continue, Back, the quiet one, a callout's) go on once per click: each step's main action
/// sits where the one before had it, so a double-click's second click pressed the next step's button too (a page
/// skipped, "Continue with Chrome" straight into the import, "Make Dew my default" past the welcome card).
@MainActor
enum SetupPress {
  /// The press is the second (or a later) click of a multiple click. Only a click just now: a press that comes as no
  /// event (VoiceOver's) finds the last one received, maybe an old double-click elsewhere.
  static var isRepeatClick: Bool {
    guard let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type),
          ProcessInfo.processInfo.systemUptime - event.timestamp < NSEvent.doubleClickInterval else { return false }
    // Pointer action: none — reads the press's click count; the buttons it guards carry their own actions
    return event.clickCount > 1
  }
}
