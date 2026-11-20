import AppKit
import SwiftUI
import Synchronization

/// The member card (Welcome's right side, and Settings › Account's left; 2026-11-18 and 2026-11-19; in
/// Settings, Arc-style, 2026-11-19): a ticket with its four corners notched, tinted Dew's peach in light and carbon in
/// dark. The person's name leads, big, at the top-left; their pixel mascot sits large under it, cut off by the card's
/// right edge, with its pet name in a retro dialogue box on its lower left; a rubber stamp of when they joined, and the
/// app icon they picked. It tilts toward the pointer anywhere over the area it's given (Welcome's right-hand side; in
/// Settings, the card itself), the edge nearest the pointer coming forward, and settles flat when the pointer leaves
/// (not under Reduce Motion or with animations off). The tint is translucent over the window's own glass, with a fine
/// grain, a flat stronger tint with Reduce Transparency. The shadow falls downward only, like the page rows': the
/// emboss's contact shadow and one soft deeper one under the card, moving away from the pointer and growing as it
/// lifts.
public struct MemberCard: View {
  let name: String
  var memberSince: Date?
  /// The mascot's key (`MemberMascot`).
  var mascot = MemberMascot.fallback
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

  public init(name: String, memberSince: Date? = nil, mascot: String = MemberMascot.fallback, fixedTilt: CGPoint? = nil,
              followsPointer: Bool = true, idPrefix: String = "setup", logo: AnyView? = nil, still: Bool = false) {
    self.name = name
    self.memberSince = memberSince
    self.mascot = mascot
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

  public static let size = CGSize(width: 256, height: 404)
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
      MemberCardLayout(art: MemberMascotArt.geometry(mascot)) {
        Text(verbatim: name)
          .font(DewFont.display(MemberCardLayout.nameSize, weight: .heavy))
          .tracking(-0.8)
          .foregroundStyle(ink)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
          .minimumScaleFactor(0.6)
          .modifier(CardID(id: still ? nil : "\(idPrefix).memberName"))
        // Pixel art, scaled without smoothing; the card's edge cuts its right side (and the raccoon's tail) off.
        DewImage.mascot(mascot)
          .resizable().interpolation(.none).aspectRatio(contentMode: .fit)
          .accessibilityLabel(Text(verbatim: MemberMascot.accessibilityLabel(mascot)))
          .modifier(CardID(id: still ? nil : "\(idPrefix).mascot.\(mascot)"))
        MemberPetBox(name: MemberMascot.name(mascot))
      }
      if let memberSince {
        MemberStamp(date: memberSince, ink: dark ? Color(red: 1, green: 180 / 255, blue: 114 / 255)
                                                : Color(red: 233 / 255, green: 120 / 255, blue: 28 / 255))
          .padding(.leading, 20).padding(.bottom, 22)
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

  /// The card as a PNG for sharing or saving (Arc's share and download): `still`, at 2x (512 × 808 px), its notches
  /// transparent.
  @MainActor public static func png(name: String, memberSince: Date?, mascot: String, dark: Bool, logo: AnyView?) -> Data? {
    let renderer = ImageRenderer(content: MemberCard(name: name, memberSince: memberSince, mascot: mascot, logo: logo, still: true)
      .environment(\.colorScheme, dark ? .dark : .light))
    renderer.scale = 2
    renderer.isOpaque = false
    guard let image = renderer.cgImage else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    // 144 dpi: pasted or opened, it shows at the card's own 256 × 404 pt, not twice that.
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

/// Where a mascot's art actually is in its square canvas (fractions of the side, y down): its lowest opaque row, and
/// each row's leftmost opaque pixel, read once from its pixels at 128 px (unsmoothed) and kept.
enum MemberMascotArt {
  struct Geometry: Sendable, Equatable {
    var bottom: CGFloat
    /// Per row, top to bottom: where its art starts (1 for an empty row).
    var lefts: [CGFloat]

    /// Where the art starts across the rows from `top` to `bottom` (fractions): the leftmost of them.
    func left(from top: CGFloat, to bottom: CGFloat) -> CGFloat {
      guard !lefts.isEmpty else { return 0 }
      let n = CGFloat(lefts.count)
      let first = min(lefts.count - 1, max(0, Int((top * n).rounded(.down))))
      let last = min(lefts.count - 1, max(first, Int((bottom * n).rounded(.up)) - 1))
      return lefts[first...last].min() ?? 0
    }
  }
  static let whole = Geometry(bottom: 1, lefts: [0])
  private static let cache = Mutex<[String: Geometry]>([:])

  static func geometry(_ key: String) -> Geometry {
    if let known = cache.withLock({ $0[key] }) { return known }
    let found = measure(key) ?? whole
    cache.withLock { $0[key] = found }
    return found
  }

  private static func measure(_ key: String) -> Geometry? {
    let n = 128
    guard let image = Bundle.dewCore.image(forResource: MemberMascot.assetName(key)),
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32),
          let context = NSGraphicsContext(bitmapImageRep: rep), let data = rep.bitmapData else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    // Pixel art: no smoothing, so no soft fringe past its real edges.
    context.imageInterpolation = .none
    image.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
    NSGraphicsContext.restoreGraphicsState()
    func opaque(_ x: Int, _ y: Int) -> Bool { data[(y * n + x) * 4 + 3] > 40 }
    guard let bottom = (0..<n).reversed().first(where: { y in (0..<n).contains { opaque($0, y) } }) else { return nil }
    let lefts = (0..<n).map { y in CGFloat((0..<n).first { opaque($0, y) } ?? n) / CGFloat(n) }
    return Geometry(bottom: CGFloat(bottom + 1) / CGFloat(n), lefts: lefts)
  }
}

/// The member card's name, mascot and pet-name box: the name at (20, 22) in a 46 pt line box, up
/// to 220 pt wide; the mascot 236 pt square at (62, 72), running past the card's right edge; the box just left of the
/// mascot's feet, its bottom on theirs. A second line of name shrinks the mascot by what it adds (its bottom-right corner
/// stays put, clear of the stamp).
struct MemberCardLayout: Layout {
  var art = MemberMascotArt.whole
  static let nameSize: CGFloat = 48
  static let nameWidth: CGFloat = 220
  static let mascotSide: CGFloat = 236

  /// One line of the name, the brand font Heavy's own (ascender to descender, about 54 pt at 48).
  private static let nameLine: CGFloat = {
    DewFont.registerBundledFonts()
    guard let font = NSFont(name: DewFont.brandPostScriptName(for: .heavy), size: nameSize) else { return 54 }
    return ceil(font.ascender - font.descender + font.leading)
  }()

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    MemberCard.size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 3 else { return }
    let line = Self.nameLine
    // Room for two lines, so a name too long for them scales down (`minimumScaleFactor`) rather than spilling.
    let name = subviews[0].sizeThatFits(ProposedViewSize(width: Self.nameWidth, height: line * 2))
    // Centred on the mock's 46 pt line, as CSS lays a line out.
    let nameTop = 22 + (46 - line) / 2
    // Anything past one line: two lines, also when scaled down to fit (a long word can make them shorter than two).
    let extra = max(0, name.height - line - 1)
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: bounds.minX + x, y: bounds.minY + y) }
    subviews[0].place(at: at(20, nameTop), anchor: .topLeading, proposal: ProposedViewSize(width: Self.nameWidth, height: name.height))
    // A second line takes its height off the mascot, from its top-left: its bottom and the part the card's edge cuts
    // stay where they are, clear of the stamp.
    let side = Self.mascotSide - extra
    // The pet name beside the mascot: its box's bottom on the art's own bottom, 8 pt left of the art across
    // the box's whole height. Art that reaches too far left for the box (a wide raccoon) moves right as much as it
    // needs, up to 48 pt, more of it cut by the card's edge; the box never goes past the name's 20 pt edge.
    let place = Self.place(art: art, side: side, extra: extra, box: subviews[2].sizeThatFits(.unspecified))
    subviews[1].place(at: at(place.mascot.x, place.mascot.y), anchor: .topLeading, proposal: ProposedViewSize(width: side, height: side))
    subviews[2].place(at: at(place.box.x, place.box.y), anchor: .topLeading, proposal: .unspecified)
  }

  /// Where the mascot (its square's top-left) and the pet-name box (its top-left) go, in the card's points.
  static func place(art: MemberMascotArt.Geometry, side: CGFloat, extra: CGFloat, box: CGSize) -> (mascot: CGPoint, box: CGPoint) {
    let feet = 72 + extra + side * art.bottom
    let artLeft = side * art.left(from: (side * art.bottom - box.height) / side, to: art.bottom)
    let shift = min(48, max(0, 20 + box.width + 8 - (62 + extra + artLeft)))
    let mascot = CGPoint(x: 62 + extra + shift, y: 72 + extra)
    return (mascot, CGPoint(x: max(20, mascot.x + artLeft - 8 - box.width), y: feet - box.height))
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

  var body: some View {
    let box = RoundedRectangle(cornerRadius: 7, style: .continuous)
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: "MEMBER SINCE").font(.system(size: 8.5, weight: .bold)).tracking(1.4)
      Text(verbatim: date.formatted(.dateTime.month(.abbreviated).year()).uppercased())
        .font(DewFont.display(17, weight: .bold)).tracking(0.6)
    }
    .foregroundStyle(ink)
    .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 6)
    .overlay { box.strokeBorder(ink, lineWidth: 2) }
    .overlay { RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(ink, lineWidth: 0.75).padding(-2.75) }
    .opacity(0.88)
    .rotationEffect(.degrees(-7))
    .accessibilityElement(children: .combine)
  }
}
