import AppKit
import SwiftUI

/// The member card (Welcome's right side, and Settings › Account's left; 2026-11-18, its layout 2026-11-23): a
/// ticket with its four corners notched, tinted Dew's peach in light and carbon in dark. A window leads at the top,
/// always the same size, in one of two shapes, the 8-bit arch or the ticket, over one of eight pixel landscapes, with
/// the person's pixel mascot in it; its pet name is a sticker stuck askew on the window's bottom-left corner. Their
/// name sits under the window; a rubber stamp of when they joined, and the app icon they picked. The mascot, landscape
/// and shape come from their user id (`MemberMascot.look(for:)`). It tilts toward the pointer anywhere over the area
/// it's given (Welcome's right-hand side; in Settings, the card itself), the edge nearest the pointer coming forward,
/// and settles flat when the pointer leaves (not under Reduce Motion or with animations off). The tint is translucent
/// over the window's own glass, with a fine grain, a flat stronger tint with Reduce Transparency. The shadow falls
/// downward only, like the page rows': the emboss's contact shadow and one soft deeper one under the card, moving away
/// from the pointer and growing as it lifts.
public struct MemberCard: View {
  let name: String
  var memberSince: Date?
  /// Its mascot, landscape and window shape (`MemberMascot.look(for:)`).
  var look = MemberMascot.look(for: nil)
  /// Snapshots only: the card held tilted toward this point (−1…1 from the area's centre, y down), lifted.
  var fixedTilt: CGPoint?
  /// Whether it tilts toward the pointer (snapshots hold it still, wherever the Mac's pointer is).
  var followsPointer = true
  /// Its E2E ids' first word: `<idPrefix>.memberName`, `<idPrefix>.mascot.<key>` ("setup" on Welcome, "account" in Settings).
  var idPrefix = "setup"
  /// The app icon in the corner. Welcome passes the app's live one (the icon pick is the step before it), and Settings
  /// gets it from the environment (`memberCardLogo`); without either, the pick as last applied (`DewImage.logoChoice`)
  /// in the Mac's Light or Dark, as the app's own logo draws it.
  var logo: AnyView?
  /// A picture of the card (share and download): flat, no shadow or tilt, a solid fill without grain, no E2E ids.
  var still = false
  @Environment(\.memberCardLogo) private var environmentLogo
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Where the pointer is (−1…1 from the area's centre, y down), and whether it's over the area.
  @State private var pointer = CGPoint.zero
  @State private var lifted = false

  public init(name: String, memberSince: Date? = nil, look: MemberLook = MemberMascot.look(for: nil), fixedTilt: CGPoint? = nil,
              followsPointer: Bool = true, idPrefix: String = "setup", logo: AnyView? = nil, still: Bool = false) {
    self.name = name
    self.memberSince = memberSince
    self.look = look
    self.fixedTilt = fixedTilt
    self.followsPointer = followsPointer
    self.idPrefix = idPrefix
    self.logo = logo
    self.still = still
  }

  /// The name on the card: the profile's name, else the part of its email before "@", else "friend".
  public static func name(for profile: DewAccount.Profile?) -> String {
    let name = profile?.name.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty { return name }
    return profile?.email.split(separator: "@").first.map(String.init) ?? "friend"
  }

  /// The ink of the name and the Dew mark in light (the setup's ink).
  private static let lightInk = Color(red: 21 / 255, green: 23 / 255, blue: 30 / 255)

  public static let size = CGSize(width: 256, height: 424)
  /// The notches' radius.
  static let notch: CGFloat = 15
  /// The most the card turns, either way, about each axis.
  static let maxTilt = 13.0
  /// The tint's opacity over the window's glass (peach in light, carbon in dark).
  static let frostTint = (light: 0.86, dark: 0.66)

  private var tilts: Bool { Motion.animationsAllowed && !Motion.reduceMotion && !reduceMotion }

  @ViewBuilder public var body: some View {
    if still { card } else { live }
  }

  private var live: some View {
    GeometryReader { area in
      let tilt = fixedTilt ?? (tilts && lifted ? pointer : .zero)
      let lift: CGFloat = fixedTilt != nil || (tilts && lifted) ? 1 : 0
      ZStack {
        deepShadow(tilt: tilt, lift: lift)
        card
      }
      .frame(width: Self.size.width, height: Self.size.height)
      .scaleEffect(1 + 0.025 * lift)
      .rotation3DEffect(.degrees(-tilt.x * Self.maxTilt), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
      .rotation3DEffect(.degrees(tilt.y * Self.maxTilt), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
      .animation(Motion.scaled(.spring(response: 0.35, dampingFraction: 0.8)), value: tilt)
      .animation(Motion.scaled(.spring(response: 0.35, dampingFraction: 0.8)), value: lift)
      .position(x: area.size.width / 2, y: area.size.height / 2)
      .contentShape(Rectangle())
      // Pointer action: none — a look: the member card tilts toward the pointer.
      .onContinuousHover { phase in
        guard tilts, followsPointer, fixedTilt == nil else { return }
        switch phase {
        case .active(let at):
          let w = max(area.size.width / 2, 1), h = max(area.size.height / 2, 1)
          pointer = CGPoint(x: min(1, max(-1, (at.x - w) / w)), y: min(1, max(-1, (at.y - h) / h)))
          lifted = true
        case .ended:
          pointer = .zero
          lifted = false
        }
      }
    }
  }

  /// The soft shadow under the card: from 30 pt below its top, 14 pt in from each side, so none shows above it; kept
  /// outside the card, so it doesn't darken the tint.
  private func deepShadow(tilt: CGPoint, lift: CGFloat) -> some View {
    let dark = colorScheme == .dark
    return RoundedRectangle(cornerRadius: 20, style: .continuous)
      .fill(Color.black.opacity((dark ? 0.55 : 0.16) * (0.55 + 0.3 * lift)))
      .frame(width: Self.size.width - 28, height: Self.size.height - 24)
      .scaleEffect(1 + 0.04 * lift)
      .offset(x: -tilt.x * 10, y: 18 + 10 + 14 * lift - 4 * tilt.y)
      .blur(radius: 18)
      .frame(width: Self.size.width, height: Self.size.height)
      .maskedOutside(reach: 70) { TicketShape(notch: Self.notch).fill(Color.black).frame(width: Self.size.width, height: Self.size.height) }
      .allowsHitTesting(false)
  }

  private var card: some View {
    let dark = colorScheme == .dark
    let shape = TicketShape(notch: Self.notch)
    let ink = dark ? Color(red: 244 / 255, green: 242 / 255, blue: 239 / 255) : Self.lightInk
    return ZStack(alignment: .topLeading) {
      // Translucent peach / carbon over the window's own glass, with a fine still grain: the frost is the window's. No
      // backdrop material in here: the window server lenses one flat, for the untilted frame, so under the tilt its
      // edges streaked and the card's parts outside it showed bare tint as bands. A flat, stronger tint with Reduce
      // Transparency.
      if reduceTransparency || still {
        // A picture of it is fully solid (it's seen on anything); on screen, Reduce Transparency's stronger tint.
        shape.fill(Swatch.peachCarbon.opacity(still ? 1 : dark ? 0.9 : 0.92))
      } else {
        shape.fill(Swatch.peachCarbon.opacity(dark ? Self.frostTint.dark : Self.frostTint.light))
        FrostGrain(dark: dark)
      }
      // The window, then the name under it, then the pet name stuck on the window's corner.
      MemberWindowView(look: look, dark: dark, idPrefix: idPrefix, still: still)
        .padding(.leading, Self.window.minX).padding(.top, Self.window.minY)
      let nameLayout = Self.nameLayout(name)
      VStack(alignment: .leading, spacing: Self.nameLineGap(nameLayout.size)) {
        ForEach(Array(nameLayout.lines.enumerated()), id: \.offset) { _, line in
          Text(verbatim: line)
            .font(DewFont.display(nameLayout.size, weight: .heavy))
            .tracking(Self.nameTracking)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
        }
      }
      .foregroundStyle(ink)
      .frame(width: Self.window.width, alignment: .leading)
      .accessibilityElement(children: .combine)
      .modifier(CardID(id: still ? nil : "\(idPrefix).memberName"))
        .padding(.leading, 20).padding(.top, Self.nameTop + Self.oneLineDrop(nameLayout))
      MemberPetBox(name: MemberMascot.name(look.mascot))
        .fixedSize()
        // A sticker: a hard printed edge in its own ink straight under it, and stuck on askew.
        .shadow(color: MemberPetBox.ink, radius: 0, x: 0, y: 1.5)
        .rotationEffect(.degrees(-8))
        .padding(.leading, 12).padding(.top, Self.window.maxY - Self.stickerRise)
      if let memberSince {
        MemberStamp(date: memberSince, ink: dark ? Color(red: 1, green: 180 / 255, blue: 114 / 255)
                                                : Color(red: 233 / 255, green: 120 / 255, blue: 28 / 255),
                    opacity: dark ? 1 : 0.88,
                    // In light the small label takes a deeper orange: the mandarin read about 2.3:1 on peach, this
                    // about 3.5:1. "NOV 2026" keeps the mandarin.
                    labelInk: dark ? nil : Color(red: 0xB5 / 255, green: 0x56 / 255, blue: 0x0C / 255))
          // 23.5 pt in: the tilted stamp's outer ring then starts on the window's and the name's left edge.
          .padding(.leading, 23.5).padding(.bottom, 22)
          .frame(width: Self.size.width, height: Self.size.height, alignment: .bottomLeading)
      }
      HStack(spacing: 6) {
        (logo ?? environmentLogo ?? AnyView(Self.pickedLogo)).frame(width: 24, height: 24)
          // In light its pale tile needs an edge on the peach (dark shows its own).
          .shadow(color: .black.opacity(dark ? 0 : 0.14), radius: 1, y: 0.5)
        Text(verbatim: "Dew").font(DewFont.display(15, weight: .bold)).foregroundStyle(ink)
      }
      .accessibilityElement(children: .combine)
      // Centred on the stamp's height.
      .padding(.trailing, 20).padding(.bottom, 30)
      .frame(width: Self.size.width, height: Self.size.height, alignment: .bottomTrailing)
    }
    .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    .clipShape(shape)
    .overlay { TicketLight(notch: Self.notch, dark: dark) }
    // In light, a hairline so the pale peach stands apart from the pale glass.
    .overlay { if !dark { shape.stroke(Color.black.opacity(0.08), lineWidth: 0.5) } }
    .background {
      // The emboss's contact shadow, outside the ticket only (none on a picture of it).
      if !still { contactShadow(shape, dark: dark) }
    }
    .accessibilityElement(children: .contain)
  }

  private func contactShadow(_ shape: TicketShape, dark: Bool) -> some View {
    shape.fill(Color.black.opacity(EmbossedEdges.shadowOpacity(dark: dark)))
      .blur(radius: EmbossedEdges.shadowBlur)
      .offset(EmbossedEdges.shadowOffset)
      .maskedOutside(reach: EmbossedEdges.shadowMaskReach) { shape.fill(Color.black) }
      .allowsHitTesting(false)
  }

  /// The card as a PNG for sharing or saving (Arc's share and download): `still`, at 2x (512 × 848 px), its notches
  /// transparent.
  @MainActor public static func png(name: String, memberSince: Date?, look: MemberLook, dark: Bool, logo: AnyView?) -> Data? {
    let renderer = ImageRenderer(content: MemberCard(name: name, memberSince: memberSince, look: look, logo: logo, still: true)
      .environment(\.colorScheme, dark ? .dark : .light))
    renderer.scale = 2
    renderer.isOpaque = false
    guard let image = renderer.cgImage else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    // 144 dpi: pasted or opened, it shows at the card's own 256 × 424 pt, not twice that.
    rep.size = size
    return rep.representation(using: .png, properties: [:])
  }

  /// "<Name>'s Dew member card.png", with no "/" or ":" (they can't be in a file name).
  public static func fileName(for name: String) -> String {
    var safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespaces)
    // Never a hidden file, and well within a file name's 255 bytes.
    while safe.hasPrefix(".") { safe = String(safe.dropFirst()).trimmingCharacters(in: .whitespaces) }
    while safe.utf8.count > 200 { safe.removeLast() }
    safe = safe.trimmingCharacters(in: .whitespaces)
    return safe.isEmpty ? "My Dew member card.png" : "\(safe)'s Dew member card.png"
  }

  /// `fileName` in `folder`, as "… (2).png", "… (3).png" when it's taken.
  public static func freeURL(in folder: URL, fileName: String) -> URL {
    let base = (fileName as NSString).deletingPathExtension
    var url = folder.appendingPathComponent(fileName)
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent("\(base) (\(n)).png")
      n += 1
    }
    return url
  }
}

/// An E2E id where there is one (a picture of the card has none: `ImageRenderer` can't draw its probe).
private struct CardID: ViewModifier {
  let id: String?
  func body(content: Content) -> some View {
    if let id { content.e2eFrame(id) } else { content }
  }
}

extension EnvironmentValues {
  /// The member card's corner logo where the app can give its live one (Settings, over the app's modal layer).
  @Entry public var memberCardLogo: AnyView? = nil
}

extension MemberCard {
  /// The app icon as last picked (`DewImage.logoChoice`, which the app keeps current), in the Mac's Light or Dark mode
  /// (not the window's: Settings can follow a theme), as the app's own logo draws it.
  static var pickedLogo: some View {
    let macDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    return DewImage.logoIcon(DewImage.logoChoice).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit)
      .environment(\.colorScheme, macDark ? .dark : .light)
  }
}

extension MemberCard {
  /// The window: at (20, 20), 216 × 194 pt, the same on every card (its size never changes).
  static let window = CGRect(x: 20, y: 20, width: 216, height: 194)
  /// The mascot's square in the window: 0.88 of its height, centred 6 pt to the right and sitting 6 pt into its bottom
  /// edge, so its feet are cut by the window as if standing behind its sill.
  static let mascotSide = (window.height * 0.88).rounded()
  /// How far the pet-name sticker's top sits above the window's bottom edge: it straddles the edge.
  static let stickerRise: CGFloat = 20
  static let nameSize: CGFloat = 42
  static let nameTracking: CGFloat = -0.8

  /// The name's lines and its one size: whole on one line at 42 pt when it fits the window's width, else broken at the
  /// space that keeps the longer line shortest. Both lines take one size, shrunk only as far as the longer one needs
  /// (never under 0.6x), so a long name keeps one size and stays inside the window's right edge. One
  /// long word breaks at a ".", "_" or "-", else anywhere (below). A name whose longer line is still too wide at 0.6x
  /// (a very long surname) is cut off with "…": no third line.
  static func nameLayout(_ name: String) -> (lines: [String], size: CGFloat) {
    DewFont.registerBundledFonts()
    let font = NSFont(name: DewFont.brandPostScriptName(for: .heavy), size: nameSize)
    func width(_ text: String) -> CGFloat {
      guard let font else { return CGFloat(text.count) * nameSize * 0.62 }
      return (text as NSString).size(withAttributes: [.font: font, .kern: nameTracking]).width
    }
    func fit(_ widest: CGFloat) -> CGFloat {
      max((nameSize * 0.6).rounded(), min(nameSize, (nameSize * window.width / max(widest, 1)).rounded(.down)))
    }
    if width(name) <= window.width { return ([name], nameSize) }
    let words = name.split(separator: " ").map(String.init)
    let widest = { (lines: [String]) in lines.map(width).max() ?? 0 }
    var splits = (1..<max(words.count, 1)).map { [words[..<$0].joined(separator: " "), words[$0...].joined(separator: " ")] }
    if words.count == 1 {
      // One word (an email's name part, "john.appleseed.2024"): whole while it fits at the floor size, else two lines
      // at the ".", "_" or "-" that keeps the longer line shortest, or anywhere when no such break fits at the floor
      // ("j.montgomeryfitzgerald"), as the old two-line wrap did (it cut off with "…").
      if width(name) * 0.6 <= window.width { return ([name], fit(width(name))) }
      let characters = Array(name)
      let cut = { (at: Int) in [String(characters[..<at]), String(characters[at...])] }
      let marks = characters.indices.dropLast().filter { ".-_".contains(characters[$0]) }.map { cut($0 + 1) }
      let fitting = marks.filter { widest($0) * 0.6 <= window.width }
      splits = fitting.isEmpty ? (1..<characters.count).map(cut) : fitting
    }
    let best = splits.min { widest($0) < widest($1) } ?? [name]
    return (best, fit(widest(best)))
  }

  /// The gap between the name's two lines: baselines 1.05x the size apart, tight as a heavy display face wants.
  static func nameLineGap(_ size: CGFloat) -> CGFloat { (1.05 * size - nameLine * size / nameSize).rounded() }

  /// One line of the name, the brand font Heavy's own (ascender to descender, about 48 pt at 42).
  private static let nameLine: CGFloat = {
    DewFont.registerBundledFonts()
    guard let font = NSFont(name: DewFont.brandPostScriptName(for: .heavy), size: nameSize) else { return 48 }
    return ceil(font.ascender - font.descender + font.leading)
  }()

  /// The name's top: its first line centred on the mock's 40 pt line from y 242, as CSS lays a line out.
  static var nameTop: CGFloat { 242 + (40 - nameLine) / 2 }

  /// A one-line name drops by half a second line, so it sits as far from the window above as from the stamp below,
  /// as a two-line name does (one-line cards left twice the gap over the stamp).
  static func oneLineDrop(_ layout: (lines: [String], size: CGFloat)) -> CGFloat {
    layout.lines.count == 1 ? (1.05 * layout.size / 2).rounded() : 0
  }
}

/// The member card's window: the look's landscape, its mascot standing in it, cut to the look's shape, with a
/// faint inner rim in dark so its edge and notches hold against the carbon, also round a black sky.
private struct MemberWindowView: View {
  let look: MemberLook
  let dark: Bool
  let idPrefix: String
  let still: Bool

  var body: some View {
    let frame = MemberCard.window, side = MemberCard.mascotSide
    let shape = MemberWindowShape(window: look.window)
    ZStack(alignment: .topLeading) {
      // Pixel art on a 2 pt grid, drawn without smoothing.
      DewImage.landscape(look.landscape)
        .resizable().interpolation(.none)
        .frame(width: frame.width, height: frame.height)
        .accessibilityHidden(true)
        .modifier(CardID(id: still ? nil : "\(idPrefix).landscape.\(look.landscape.rawValue)"))
      DewImage.mascot(look.mascot)
        .resizable().interpolation(.none).aspectRatio(contentMode: .fit)
        .frame(width: side, height: side)
        .accessibilityLabel(Text(verbatim: MemberMascot.accessibilityLabel(look.mascot)))
        .modifier(CardID(id: still ? nil : "\(idPrefix).mascot.\(look.mascot)"))
        .padding(.leading, (frame.width - side) / 2 + 6).padding(.top, frame.height - side + 6)
    }
    .frame(width: frame.width, height: frame.height, alignment: .topLeading)
    .clipShape(shape)
    // A 1 pt rim inside the edge in dark (a 2 pt stroke, half of it cut away by the shape).
    .overlay { if dark { shape.stroke(Color.white.opacity(0.14), lineWidth: 2).clipShape(shape) } }
    .modifier(CardID(id: still ? nil : "\(idPrefix).window.\(look.window.rawValue)"))
  }
}

/// The window with its pet-name sticker on its corner, as on the card, for the snapshots' sheet of every mascot.
public struct MemberWindowSample: View {
  let look: MemberLook
  @Environment(\.colorScheme) private var colorScheme

  public init(look: MemberLook) { self.look = look }

  public var body: some View {
    ZStack(alignment: .topLeading) {
      MemberWindowView(look: look, dark: colorScheme == .dark, idPrefix: "", still: true)
      MemberPetBox(name: MemberMascot.name(look.mascot))
        .fixedSize()
        .shadow(color: MemberPetBox.ink, radius: 0, x: 0, y: 1.5)
        .rotationEffect(.degrees(-8))
        .padding(.leading, 12 - MemberCard.window.minX).padding(.top, MemberCard.window.height - MemberCard.stickerRise)
    }
    .frame(width: MemberCard.window.width, height: MemberCard.window.height + 24, alignment: .topLeading)
  }
}

/// The window's outline: the ticket (notched corners, as the card's own) or the arch, a half circle across the top
/// built from 8 pt steps like 8-bit art, then straight sides down to a flat bottom.
struct MemberWindowShape: Shape {
  var window: MemberWindow

  func path(in rect: CGRect) -> Path {
    switch window {
    case .ticket: return TicketShape(notch: 16).path(in: rect)
    case .arch: return Self.arch(in: rect, step: 8)
    }
  }

  /// Each 8 pt row of the half circle is as wide as the circle at the row's lower edge, rounded out to whole steps.
  static func arch(in rect: CGRect, step: CGFloat) -> Path {
    let radius = rect.width / 2
    var rows: [(inset: CGFloat, top: CGFloat, bottom: CGFloat)] = []
    var top: CGFloat = 0
    while top < radius {
      let bottom = min(radius, top + step)
      let half = min(radius, (max(0, radius * radius - (radius - bottom) * (radius - bottom)).squareRoot() / step).rounded(.up) * step)
      rows.append((radius - half, top, bottom))
      top += step
    }
    var points = [CGPoint(x: 0, y: rect.height), CGPoint(x: 0, y: radius)]
    for row in rows.reversed() { points += [CGPoint(x: row.inset, y: row.bottom), CGPoint(x: row.inset, y: row.top)] }
    for row in rows { points += [CGPoint(x: rect.width - row.inset, y: row.top), CGPoint(x: rect.width - row.inset, y: row.bottom)] }
    points += [CGPoint(x: rect.width, y: radius), CGPoint(x: rect.width, y: rect.height)]
    var path = Path()
    path.addLines(points.map { CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y) })
    path.closeSubpath()
    return path
  }
}

/// The member card's outline: a rectangle with each corner scooped inward by a quarter circle of radius `notch`.
struct TicketShape: Shape {
  var notch: CGFloat

  func path(in rect: CGRect) -> Path {
    let r = min(notch, rect.width / 2, rect.height / 2)
    var p = Path()
    p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
    Self.arc(&p, CGPoint(x: rect.maxX, y: rect.minY), r, 180, 90)
    p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
    Self.arc(&p, CGPoint(x: rect.maxX, y: rect.maxY), r, 270, 180)
    p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
    Self.arc(&p, CGPoint(x: rect.minX, y: rect.maxY), r, 360, 270)
    p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
    Self.arc(&p, CGPoint(x: rect.minX, y: rect.minY), r, 90, 0)
    p.closeSubpath()
    return p
  }

  /// A line along the circle round `center` from `from` to `to` degrees (y down, so 90 is straight down), in 16 steps:
  /// each notch bulges into the card.
  static func arc(_ p: inout Path, _ center: CGPoint, _ r: CGFloat, _ from: Double, _ to: Double) {
    for i in 0...16 {
      let a = (from + (to - from) * Double(i) / 16) * .pi / 180
      p.addLine(to: CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
    }
  }
}

/// `EmbossedEdges`'s thin light, along the ticket: from the bottom-right notch, up the right side, round the top-right
/// notch, along the top, into the top-left notch, with the emboss's stops and peak.
private struct TicketLight: View {
  var notch: CGFloat
  var dark: Bool

  var body: some View {
    GeometryReader { g in
      let peak = EmbossedEdges.lightPeak(dark: dark)
      TicketLightPath(notch: notch, inset: 0.375)
        .stroke(LinearGradient(stops: EmbossedEdges.lightStops(for: g.size, peak: peak), startPoint: .topLeading, endPoint: .bottomTrailing),
                style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
    }
    .allowsHitTesting(false)
  }
}

private struct TicketLightPath: Shape {
  var notch: CGFloat
  var inset: CGFloat

  func path(in rect: CGRect) -> Path {
    let r = min(notch, rect.width / 2, rect.height / 2) + inset
    let br = CGPoint(x: rect.maxX, y: rect.maxY), tr = CGPoint(x: rect.maxX, y: rect.minY), tl = CGPoint(x: rect.minX, y: rect.minY)
    var p = Path()
    p.move(to: CGPoint(x: br.x - r * 0.7071, y: br.y - r * 0.7071))
    TicketShape.arc(&p, br, r, 225, 270)
    p.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY + r))
    TicketShape.arc(&p, tr, r, 90, 180)
    p.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY + inset))
    TicketShape.arc(&p, tl, r, 0, 45)
    return p
  }
}

/// The member card's frost: sparse 1 pt specks, light and dark, at a few per cent, laid out once from a fixed seed (the
/// same on every launch and in snapshots) and drawn in the card, so they tilt with it. Nothing is read from the screen.
private struct FrostGrain: View {
  var dark: Bool

  /// Speck positions in the card's points, about one per 36 pt², half light and half dark.
  private static let specks: (light: [CGPoint], dark: [CGPoint]) = {
    var seed: UInt64 = 0x6D65_6D62_6572_2D63 // "member-c"
    func next() -> UInt64 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return seed >> 33
    }
    let size = MemberCard.size
    let count = Int(size.width * size.height / 36)
    var light: [CGPoint] = [], darkSpecks: [CGPoint] = []
    for i in 0..<count {
      let p = CGPoint(x: CGFloat(next() % UInt64(size.width)), y: CGFloat(next() % UInt64(size.height)))
      if i.isMultiple(of: 2) { light.append(p) } else { darkSpecks.append(p) }
    }
    return (light, darkSpecks)
  }()

  var body: some View {
    Canvas { context, _ in
      var light = Path(), darkPath = Path()
      for p in Self.specks.light { light.addRect(CGRect(origin: p, size: CGSize(width: 1, height: 1))) }
      for p in Self.specks.dark { darkPath.addRect(CGRect(origin: p, size: CGSize(width: 1, height: 1))) }
      context.fill(light, with: .color(.white.opacity(dark ? 0.04 : 0.05)))
      context.fill(darkPath, with: .color(.black.opacity(dark ? 0.05 : 0.03)))
    }
    .frame(width: MemberCard.size.width, height: MemberCard.size.height)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// "Member since" as a rubber stamp, tilted, in mandarin ink: a rounded border with a thin ring just outside it.
private struct MemberStamp: View {
  let date: Date
  let ink: Color
  /// Ink strength: full in dark, where the small "MEMBER SINCE" read weak on carbon at 0.88.
  var opacity: Double = 0.88
  /// The "MEMBER SINCE" line's ink, when it differs from the date's.
  var labelInk: Color?

  var body: some View {
    let box = RoundedRectangle(cornerRadius: 7, style: .continuous)
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: "MEMBER SINCE").font(.system(size: 8.5, weight: .bold)).tracking(1.4).foregroundStyle(labelInk ?? ink)
      Text(verbatim: date.formatted(.dateTime.month(.abbreviated).year()).uppercased())
        .font(DewFont.display(17, weight: .bold)).tracking(0.6)
    }
    .foregroundStyle(ink)
    .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 6)
    .overlay { box.strokeBorder(ink, lineWidth: 2) }
    .overlay { RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(ink, lineWidth: 0.75).padding(-2.75) }
    .opacity(opacity)
    .rotationEffect(.degrees(-7))
    .accessibilityElement(children: .combine)
  }
}
