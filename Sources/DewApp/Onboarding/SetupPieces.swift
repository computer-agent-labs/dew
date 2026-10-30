import AppKit
import DewCore
import SwiftUI

// The parts of the setup's steps: the sign-in's card, with the step on the left (its header,
// title, content, then the actions at the bottom) and the app as glass on the right. The look is the sign-in card's
// (`SignInCard.swift`): its glass, type, colours and button style.

/// The setup's colours beyond the card's: the badges' gradient, the glass fills' ink and paper.
enum SetupColors {
  static let mandarin = SignInCardColors.mandarin
  static let raspberry = SignInCardColors.raspberry
  static let grape = SignInCardColors.grape
  /// A badge's, a radio's and a check's fill.
  static let badgeGradient = LinearGradient(colors: [mandarin, raspberry], startPoint: .topLeading, endPoint: .bottomTrailing)
  /// The card's static backgrounds (`Palette`), for glass filled like the frame.
  static let paper = Color(red: 1, green: 252 / 255, blue: 250 / 255)
  static let ink = Color(red: 21 / 255, green: 23 / 255, blue: 30 / 255)
}

/// The setup's sizes.
enum SetupMetrics {
  /// The card (the window).
  static let cardSize = Metrics.signInWindowSize
  static let columnWidth = SignInCardMetrics.columnWidth
  /// The room kept under the main action for a quiet one, so the main action sits in one place on every step.
  static let secondaryRoom: CGFloat = 34
}

/// Back, then the steps as dots (the current one a short bar, the gradient's), where the sign-in has its logo.
struct SetupStepHeader: View {
  let step: Int
  let count: Int
  var canGoBack = true
  /// No way back once a step is done (a finished import): the dots stay, the chevron goes.
  var showsBack = true
  let back: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      // Without a way back the chevron goes and the dots sit on the title's edge.
      if showsBack {
      Button(action: back) {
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
      .e2eFrame("setup.back")
      }
      HStack(spacing: 5) {
        ForEach(1...max(1, count), id: \.self) { index in
          Capsule()
            .fill(index == step ? AnyShapeStyle(SignInCardColors.gradient) : AnyShapeStyle(Color.primary.opacity(index < step ? 0.35 : 0.14)))
            .frame(width: index == step ? 18 : 6, height: 6)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Step \(step) of \(count)"))
      .e2eFrame("setup.steps")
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
      Text(subtitle).font(.system(size: 13.5)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// The step's main action: the brand's gradient, full width, never faded; while something runs, its progress fills it
/// from the left.
struct SetupPrimaryButton: View {
  let title: String
  var icon: String?
  /// 0…1 while it runs.
  var progress: Double?
  var id = "setup.primary"
  let action: () -> Void

  var body: some View {
    Button(action: action) {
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
    .allowsHitTesting(progress == nil)
    .e2eFrame(id)
  }
}

/// A quiet action under the main one ("Start fresh", "Not now").
struct SetupSecondaryButton: View {
  let title: String
  var id = "setup.secondary"
  let action: () -> Void

  var body: some View {
    Button(title, action: action)
      .buttonStyle(SignInCardButtonStyle(.quiet))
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
    .background { SignInGlass(cornerRadius: cornerRadius) }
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
        .overlay { if dark { shape.fill(SetupColors.mandarin.opacity(0.1)) } }
        .overlay { shape.strokeBorder(SetupColors.mandarin, lineWidth: 1.5) }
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

/// A single choice. On: the gradient's disc with a check; off: an empty ring.
struct SetupRadio: View {
  let on: Bool
  var size: CGFloat = 18

  var body: some View {
    ZStack {
      Circle().strokeBorder(Color.primary.opacity(on ? 0 : 0.22), lineWidth: 1.5)
      if on {
        Circle().fill(SetupColors.badgeGradient)
        Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(.white)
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
        shape.fill(SetupColors.badgeGradient)
        Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .heavy)).foregroundStyle(.white)
      } else {
        // Strong enough to hold in a dimmed row.
        shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.5)
      }
    }
    .frame(width: size, height: size)
  }
}

/// A switch: macOS's shape, on in the brand's gradient.
struct SetupSwitch: View {
  let on: Bool

  var body: some View {
    Capsule()
      .fill(on ? AnyShapeStyle(SignInCardColors.gradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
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
      .foregroundStyle(done ? Color.green : Color.white)
      .frame(width: 18, height: 18)
      .background(Circle().fill(done ? AnyShapeStyle(Color.green.opacity(0.18)) : AnyShapeStyle(SetupColors.badgeGradient)))
  }
}

/// A small text button in a callout ("Try again", "Open Settings").
struct SetupCalloutAction: Identifiable {
  let title: String
  let id: String
  let run: () -> Void
}

/// What macOS is about to ask, said before it asks (or, green, what happened; or what went wrong and what to do): a row
/// with an icon on a disc, a bold line and a plain one (it takes **bold**), and its actions under them.
struct SetupPromptCallout: View {
  let icon: String
  let title: String
  let detail: String
  /// Green once it's done (the import's result), instead of the heads-up's mandarin.
  var done = false
  var actions: [SetupCalloutAction] = []
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let tint = done ? Color.green : SetupColors.mandarin
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    HStack(alignment: .center, spacing: 7) {
      Image(systemName: icon)
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(.white)
        .frame(width: 22, height: 22)
        .background(Circle().fill(done ? AnyShapeStyle(Color.green) : AnyShapeStyle(SetupColors.badgeGradient)))
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
        Text(LocalizedStringKey(detail)).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !actions.isEmpty {
          HStack(spacing: 14) {
            ForEach(actions) { action in
              Button(action.title, action: action.run)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SetupColors.mandarin)
                .e2eFrame("setup.callout.\(action.id)")
            }
          }
          .padding(.top, 5)
        }
      }
      Spacer(minLength: 0)
    }
    // The disc and the text on the lists' columns (disc centre 19 pt in, text 37 pt in).
    .padding(.leading, 8)
    .padding(.trailing, 11)
    .padding(.vertical, 9)
    .background {
      // The list's own neutral glass, only its edge tinted: the colour is the disc's.
      shape.fill(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.55))
        .overlay { shape.strokeBorder(tint.opacity(0.35), lineWidth: 1) }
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

/// Up to four browsers' icons in a 2 × 2 grid on one white plate, in an icon's place (the "More browsers" row), like a
/// folder of apps.
struct SetupIconGrid: View {
  let images: [NSImage?]
  var size: CGFloat = 32
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let plate = size * 0.8
    let cell = plate * 0.47
    RoundedRectangle(cornerRadius: plate * 0.225, style: .continuous).fill(.white.opacity(colorScheme == .dark ? 0.92 : 1))
      .frame(width: plate, height: plate)
      .overlay {
        VStack(spacing: plate * 0.02) {
          ForEach(0..<2, id: \.self) { row in
            HStack(spacing: plate * 0.02) {
              ForEach(0..<2, id: \.self) { column in
                let index = row * 2 + column
                Group {
                  if index < images.count, let image = images[index] {
                    // The browsers' own icons, full colour, filling their cells (their art is 80 % of the canvas).
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: cell * 1.24, height: cell * 1.24)
                  } else {
                    Color.clear
                  }
                }
                .frame(width: cell, height: cell)
              }
            }
          }
        }
      }
      .shadow(color: .black.opacity(0.14), radius: 1.4, y: 0.8)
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
