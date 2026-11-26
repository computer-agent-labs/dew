import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Off-screen renders (SwiftUI `ImageRenderer`, no window) of the tab-drag preview and the toast stack: whatever they
/// draw past their cards (count badge, stacked card, shadows) must be whole, and everything else fully transparent.
///
/// Set `DEW_RENDER_DIR` (xcodebuild: `TEST_RUNNER_DEW_RENDER_DIR=/tmp`) to also write the renders as PNGs into
/// `<dir>/drag-preview/` and `<dir>/toast-shadow/`.
@MainActor
final class FloatingChromeRenderTests: XCTestCase {
  private typealias L = TabDragPreviewLayout
  private let rowWidth: CGFloat = 250

  // MARK: Drag preview layout

  func testDragPanelHoldsTheWholePreview() {
    for sidebarWidth in stride(from: CGFloat(150), through: 400, by: 25) {
      let rowWidth = L.rowWidth(sidebarWidth: sidebarWidth)
      let panel = CGRect(origin: .zero, size: L.panelSize(rowWidth: rowWidth))
      let card = L.rowCardFrame(rowWidth: rowWidth)
      let badge = L.rowBadgeFrame(rowWidth: rowWidth)
      let shadowRoom = card.insetBy(dx: -3, dy: -3)
      let stacked = card.offsetBy(dx: L.rowStackOffset, dy: L.rowStackOffset).insetBy(dx: -3, dy: -3)
      let mini = L.miniWindowFrame(rowWidth: rowWidth)
      let miniStacked = mini.offsetBy(dx: L.miniWindowStackOffset, dy: L.miniWindowStackOffset).insetBy(dx: -3, dy: -3)
      for (name, rect) in [("badge", badge), ("card shadow", shadowRoom), ("stacked card", stacked),
                           ("mini window", mini.insetBy(dx: -3, dy: -3)), ("stacked mini window", miniStacked)] {
        XCTAssertTrue(panel.contains(rect), "\(name) \(rect) outside panel \(panel) (sidebar \(sidebarWidth))")
      }
      // Badge: centred on the card's right edge, top-aligned with the card.
      XCTAssertEqual(badge.midX, card.maxX)
      XCTAssertEqual(badge.minY, card.minY)
      // The row's vertical midpoint stays on the cursor (old panel origin `mouse − (w/2, h − 18)`).
      XCTAssertEqual(L.cursorOffsetFromTop, card.midY)
      XCTAssertEqual(card.midX, panel.midX)
    }
  }

  // MARK: Drag preview renders

  func testMultiPageDragShowsWholeBadgeStackAndNoBox() throws {
    let palette = Palette(setting: .light)
    let image = try render(preview(count: 3, outside: false), size: L.panelSize(rowWidth: rowWidth), palette: palette,
                           save: "drag-preview/multi-drag.png")
    let card = L.rowCardFrame(rowWidth: rowWidth)
    let badge = L.rowBadgeFrame(rowWidth: rowWidth)

    // The badge is whole: its accent pixels span a full 20 pt circle around the expected frame, inside the image.
    let accent = try XCTUnwrap(image.boundingBox { $0.alpha > 0.9 && $0.isClose(to: resolved(palette.accent), tolerance: 0.12) })
    XCTAssertTrue(image.bounds.insetBy(dx: 1, dy: 1).contains(accent), "badge \(accent) touches the image edge")
    XCTAssertEqual(accent.width, L.badgeDiameter, accuracy: 1.5)
    XCTAssertEqual(accent.height, L.badgeDiameter, accuracy: 1.5)
    XCTAssertEqual(accent.midX, badge.midX, accuracy: 1)
    XCTAssertEqual(accent.midY, badge.midY, accuracy: 1)
    XCTAssertEqual(accent.midX, card.maxX, accuracy: 1, "badge centred on the card's right edge")

    // Stacked card: visible below and right of the front card (offset 5, 5).
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.midX, y: card.maxY + 3)).alpha, 0.9)
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.maxX + 3, y: card.midY + 5)).alpha, 0.9)

    // The card's shadow continues past its rectangle (the old clip stopped it at the edge: a light box behind the
    // rounded card), and fades out to nothing.
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.minX - 1, y: card.midY)).alpha, 0.02)
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.midX, y: card.minY - 1)).alpha, 0.02)
    XCTAssertEqual(image.pixel(at: CGPoint(x: card.minX - 8, y: card.midY)).alpha, 0)
    try assertTransparentOutside([card.insetBy(dx: -8, dy: -8), card.offsetBy(dx: 5, dy: 5).insetBy(dx: -8, dy: -8), badge],
                                 in: image)
  }

  func testSinglePageDragHasNoBadgeOrStack() throws {
    let palette = Palette(setting: .light)
    let image = try render(preview(count: 1, outside: false), size: L.panelSize(rowWidth: rowWidth), palette: palette,
                           save: "drag-preview/single-drag.png")
    let card = L.rowCardFrame(rowWidth: rowWidth)
    XCTAssertNil(image.boundingBox { $0.alpha > 0.9 && $0.isClose(to: resolved(palette.accent), tolerance: 0.12) }, "no count badge")
    XCTAssertLessThan(image.pixel(at: CGPoint(x: card.midX, y: card.maxY + 4)).alpha, 0.2, "no stacked card")
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: card.minX - 1, y: card.midY)).alpha, 0.02, "shadow not clipped")
    try assertTransparentOutside([card.insetBy(dx: -8, dy: -8)], in: image)
  }

  func testMultiPageMiniWindowKeepsBadgeInside() throws {
    let palette = Palette(setting: .light)
    let image = try render(preview(count: 4, outside: true), size: L.panelSize(rowWidth: rowWidth), palette: palette,
                           save: "drag-preview/multi-drag-outside-window.png")
    let mini = L.miniWindowFrame(rowWidth: rowWidth)
    // Right half only: the mock's middle traffic light is mandarin too.
    let rightHalf = CGRect(x: mini.midX, y: 0, width: image.bounds.width - mini.midX, height: image.bounds.height)
    let accent = try XCTUnwrap(image.boundingBox(in: rightHalf) {
      $0.alpha > 0.9 && $0.isClose(to: resolved(palette.accent), tolerance: 0.12)
    })
    XCTAssertTrue(mini.contains(accent), "badge \(accent) inside the mini window \(mini)")
    XCTAssertEqual(accent.width, L.badgeDiameter, accuracy: 1.5)
    XCTAssertEqual(accent.maxX, mini.maxX - L.miniWindowBadgeInset, accuracy: 1)
    XCTAssertGreaterThan(image.pixel(at: CGPoint(x: mini.midX, y: mini.maxY + 4)).alpha, 0.9, "stacked mini window")
    try assertTransparentOutside([mini.insetBy(dx: -8, dy: -8), mini.offsetBy(dx: 8, dy: 8).insetBy(dx: -8, dy: -8)], in: image)
  }

  /// The row's insertion transition stays applied (identity state) while the preview shows: it must not clip.
  func testMaskedScaleIdentityDoesNotClipOverhang() throws {
    let view = Rectangle().fill(Color.blue).frame(width: 40, height: 20)
      .overlay(alignment: .topTrailing) { Circle().fill(Color.red).frame(width: 20, height: 20).offset(x: 10, y: -10) }
      .modifier(MaskedScaleY(scale: 1, anchor: .top))
      .padding(20)
    let image = try render(view, size: CGSize(width: 80, height: 60), palette: Palette(setting: .light))
    let red = try XCTUnwrap(image.boundingBox { $0.alpha > 0.9 && $0.r > 0.8 && $0.g < 0.3 && $0.b < 0.3 })
    XCTAssertEqual(red.width, 20, accuracy: 1)
    XCTAssertEqual(red.height, 20, accuracy: 1)
  }

  // MARK: Toast stack

  func testToastDepthStackOverlapsAtRestAndFansOutWhenHovered() {
    let rest = ToastDepthStack.frames(heights: [70, 70, 70], hovered: false)
    XCTAssertEqual(rest.tops[0], 0)
    XCTAssertEqual(rest.tops[1], 4 * 0.9, accuracy: 1e-9)
    XCTAssertEqual(rest.tops[2], 4 * 0.9 + 8 * 0.95, accuracy: 1e-9)
    XCTAssertEqual(rest.height, 4 * 0.9 + 8 * 0.95 + 70, accuracy: 1e-9)
    let hovered = ToastDepthStack.frames(heights: [70, 60, 80], hovered: true)
    XCTAssertEqual(hovered.tops, [0, 80, 150])
    XCTAssertEqual(hovered.height, 230)
    // Cards past the third step never move above the previous one.
    let five = ToastDepthStack.frames(heights: [70, 70, 70, 70, 70], hovered: false)
    XCTAssertEqual(five.tops[0], five.tops[1])
    XCTAssertEqual(five.tops[1], five.tops[2])
  }

  func testToastStackShadowIsPerCardAndNotClipped() throws {
    let palette = Palette(setting: .light)
    let size = CGSize(width: 500, height: 460)
    for hovered in [false, true] {
      let name = hovered ? "hovered" : "rest"
      let image = try render(toastStack(count: 3, hovered: hovered), size: size, palette: palette,
                             save: "toast-shadow/toast-stack-\(name).png")
      let cards = toastCardFrames(count: 3, hovered: hovered, size: size)
      let front = try XCTUnwrap(cards.last)
      let top = try XCTUnwrap(cards.first)

      // The shadow reaches past every side of the stack (the old clip cut it at the widest card's sides, at its
      // bottom edge and 20 pt above the top card) ...
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: front.minX - 1, y: front.midY)).alpha, 0.03, name)
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: front.maxX + 1, y: front.midY)).alpha, 0.03, name)
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: front.midX, y: front.maxY + 1)).alpha, 0.03, name)
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: top.midX, y: top.minY - 1)).alpha, 0.03, name)
      // ... and fades out to nothing without a step (a clip edge drops a visible shadow straight to 0), also beside
      // the older, scaled-down cards, where the old clip left a band as wide as the front card.
      var scans = [("left", CGPoint(x: front.minX - 1, y: front.midY), CGVector(dx: -0.5, dy: 0)),
                   ("right", CGPoint(x: front.maxX + 1, y: front.midY), CGVector(dx: 0.5, dy: 0)),
                   ("up", CGPoint(x: top.midX, y: top.minY - 1), CGVector(dx: 0, dy: -0.5)),
                   ("down", CGPoint(x: front.midX, y: front.maxY + 1), CGVector(dx: 0, dy: 0.5))]
      if !hovered {
        scans.append(("left of the oldest card", CGPoint(x: top.minX - 1, y: top.minY + 1.5), CGVector(dx: -0.5, dy: 0)))
      }
      for (label, start, step) in scans {
        try assertFadesOut(image, from: start, step: step, "\(name) \(label)")
      }
      // ... and nothing but the cards and their shadow falloff is drawn.
      let union = cards.reduce(cards[0]) { $0.union($1) }
      try assertTransparentOutside([union.insetBy(dx: -40, dy: -40)], in: image)
      if !hovered {
        // At rest the older cards peek 3.6 / 7.6 pt above the front one (no gaps between them).
        XCTAssertEqual(front.minY - top.minY, 4 * 0.9 + 8 * 0.95, accuracy: 0.5)
        XCTAssertGreaterThan(image.pixel(at: CGPoint(x: front.midX, y: front.minY - 2)).alpha, 0.9, "older card behind")
      }
    }
  }

  func testGlassToastStackRendersSingleAndStackedCards() throws {
    let palette = Palette(setting: .light)
    let size = CGSize(width: 500, height: 460)
    // Single glass card renders whole and casts no stack-level solid shadow past its bounds.
    let single = try render(toastStack(count: 1, hovered: false, glass: true), size: size, palette: palette)
    let singleCard = try XCTUnwrap(toastCardFrames(count: 1, hovered: false, size: size).first)
    XCTAssertGreaterThan(single.pixel(at: CGPoint(x: singleCard.midX, y: singleCard.midY)).alpha, 0.9)
    XCTAssertEqual(single.pixel(at: CGPoint(x: singleCard.minX - 10, y: singleCard.midY)).alpha, 0)

    // Stacked glass cards keep the older cards' peek strip above the front card at rest and fan out on hover.
    for hovered in [false, true] {
      let image = try render(toastStack(count: 3, hovered: hovered, glass: true), size: size, palette: palette)
      let cards = toastCardFrames(count: 3, hovered: hovered, size: size)
      let front = try XCTUnwrap(cards.last)
      let top = try XCTUnwrap(cards.first)
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: front.midX, y: front.midY)).alpha, 0.9)
      // Oldest card at rest sits at opacity 0.90 (~229/255 ≈ 0.898 after 8-bit quantization).
      XCTAssertGreaterThan(image.pixel(at: CGPoint(x: top.midX, y: top.minY + 2)).alpha, 0.85)
    }
  }

  // MARK: Fixtures

  private func preview(count: Int, outside: Bool) -> some View {
    TabDragPreview(title: "Synthetic page title for a drag preview", rowWidth: rowWidth, count: count,
                   isOutsideWindow: outside, showsStack: true) { size in
      RoundedRectangle(cornerRadius: 3.2).fill(Color(red: 0.2, green: 0.4, blue: 0.9)).frame(width: size, height: size)
    }
  }

  private struct SyntheticToast: Identifiable {
    let id: Int
  }

  /// Same chrome as the app's `ToastCardView`: 15 / 18 / 15 padding, palette background, r7, 0.5 pt border.
  private struct SyntheticToastCard: View {
    let index: Int
    @Environment(Palette.self) private var palette
    var body: some View {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 0) {
          Circle().fill(palette.accent).frame(width: 18, height: 18).frame(width: 30, alignment: .leading)
          Text("Synthetic toast \(index + 1)").font(.body.weight(.medium)).lineLimit(1)
          Spacer(minLength: 8)
        }
        Text("Synthetic toast body text.").font(.body).foregroundStyle(.secondary).padding(.leading, 30)
      }
      .padding(.top, 15)
      .padding(.horizontal, 18)
      .padding(.bottom, 15)
      .frame(height: Self.height)
      .background(palette.background)
      .clipShape(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5))
    }
    static let height: CGFloat = 72
  }

  /// Placement like the app's `ToastStackView` (bottom-centred), with `toastRoomBelow` extra points under the stack so
  /// the render shows the whole shadow (in the app the window's bottom edge is 13 pt below the cards).
  private func toastStack(count: Int, hovered: Bool, glass: Bool = false) -> some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      ToastStack(items: (0..<count).map(SyntheticToast.init), hovered: hovered, showsClearAll: false, glass: glass,
                 onHover: { _ in }, onClearAll: {}) { toast in
        SyntheticToastCard(index: toast.id)
      }
    }
    .padding(.bottom, toastRoomBelow)
  }

  private let toastRoomBelow: CGFloat = 40

  /// Visible card frames (after the top-anchored scale), oldest first, in a `size` canvas.
  private func toastCardFrames(count: Int, hovered: Bool, size: CGSize) -> [CGRect] {
    let heights = Array(repeating: SyntheticToastCard.height, count: count)
    let frames = ToastDepthStack.frames(heights: heights, hovered: hovered)
    let stackTop = size.height - toastRoomBelow - ToastStack<SyntheticToast, SyntheticToastCard>.bottomMargin - frames.height
    let midX = size.width / 2
    return frames.tops.enumerated().map { index, top in
      let scale = ToastStackLayout.scale(position: ToastStackLayout.position(index: index, count: count), hovered: hovered)
      let width = ToastStack<SyntheticToast, SyntheticToastCard>.width * scale
      return CGRect(x: midX - width / 2, y: stackTop + top, width: width, height: heights[index] * scale)
    }
  }

  // MARK: Rendering

  private func resolved(_ color: Color) -> RenderedImage.Pixel {
    var environment = EnvironmentValues()
    environment.colorScheme = .light
    let c = color.resolve(in: environment)
    return RenderedImage.Pixel(r: Double(c.red), g: Double(c.green), b: Double(c.blue), alpha: Double(c.opacity))
  }

  private func render(_ view: some View, size: CGSize, palette: Palette, save name: String? = nil) throws -> RenderedImage {
    let content = view
      .frame(width: size.width, height: size.height, alignment: .top)
      .environment(palette)
      .environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    renderer.isOpaque = false
    let image = try XCTUnwrap(renderer.cgImage, "render failed")
    if let name, let dir = ProcessInfo.processInfo.environment["DEW_RENDER_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
    return try XCTUnwrap(RenderedImage(image, scale: 2))
  }

  /// Walking from `start` in `step`s, alpha never rises (beyond rounding) and reaches 0 from at most 2.5 / 255: a
  /// shadow's tail, not a clip edge.
  private func assertFadesOut(_ image: RenderedImage, from start: CGPoint, step: CGVector, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) throws {
    var previous = image.pixel(at: start).alpha
    for i in 1...200 {
      let p = CGPoint(x: start.x + step.dx * CGFloat(i), y: start.y + step.dy * CGFloat(i))
      guard image.bounds.contains(p) else { return XCTFail("\(label): still \(previous) at the image edge", file: file, line: line) }
      let alpha = image.pixel(at: p).alpha
      XCTAssertLessThanOrEqual(alpha, previous + 1.5 / 255, "\(label): shadow grows again at \(p)", file: file, line: line)
      if alpha == 0 {
        XCTAssertLessThanOrEqual(previous, 2.5 / 255, "\(label): hard edge at \(p) (\(previous) → 0)", file: file, line: line)
        return
      }
      previous = alpha
    }
    XCTFail("\(label): shadow never fades out", file: file, line: line)
  }

  /// Every pixel outside `keep` (point rects) is fully transparent.
  private func assertTransparentOutside(_ keep: [CGRect], in image: RenderedImage, file: StaticString = #filePath,
                                        line: UInt = #line) throws {
    var offenders = 0
    var first: CGPoint?
    for y in 0..<image.height {
      for x in 0..<image.width {
        let p = CGPoint(x: (CGFloat(x) + 0.5) / image.scale, y: (CGFloat(y) + 0.5) / image.scale)
        guard !keep.contains(where: { $0.contains(p) }) else { continue }
        if image.alpha(x: x, y: y) > 0 {
          offenders += 1
          if first == nil { first = p }
        }
      }
    }
    XCTAssertEqual(offenders, 0, "\(offenders) non-transparent pixels outside the cards (first at \(String(describing: first)))",
                   file: file, line: line)
    for corner in [CGPoint(x: 0, y: 0), CGPoint(x: image.width - 1, y: 0), CGPoint(x: 0, y: image.height - 1),
                   CGPoint(x: image.width - 1, y: image.height - 1)] {
      XCTAssertEqual(image.alpha(x: Int(corner.x), y: Int(corner.y)), 0, "corner \(corner)", file: file, line: line)
    }
  }
}

/// RGBA (premultiplied) pixels of a rendered image, top-left origin; positions in points.
struct RenderedImage {
  struct Pixel {
    var r, g, b, alpha: Double
    func isClose(to other: Pixel, tolerance: Double) -> Bool {
      abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }
  }

  let width: Int
  let height: Int
  let scale: CGFloat
  private let bytes: [UInt8]

  init?(_ image: CGImage, scale: CGFloat) {
    let (w, h) = (image.width, image.height)
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    width = w
    height = h
    self.scale = scale
    bytes = data
  }

  var bounds: CGRect { CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale) }

  func alpha(x: Int, y: Int) -> Double { Double(bytes[(y * width + x) * 4 + 3]) / 255 }

  func pixel(x: Int, y: Int) -> Pixel {
    let i = (y * width + x) * 4
    let a = Double(bytes[i + 3]) / 255
    guard a > 0 else { return Pixel(r: 0, g: 0, b: 0, alpha: 0) }
    return Pixel(r: Double(bytes[i]) / 255 / a, g: Double(bytes[i + 1]) / 255 / a, b: Double(bytes[i + 2]) / 255 / a, alpha: a)
  }

  /// Pixel under the point `p` (points, top-left origin).
  func pixel(at p: CGPoint) -> Pixel {
    let x = min(max(Int((p.x * scale).rounded(.down)), 0), width - 1)
    let y = min(max(Int((p.y * scale).rounded(.down)), 0), height - 1)
    return pixel(x: x, y: y)
  }

  /// Bounding box (points) of the pixels matching `predicate`, optionally only within `region` (points).
  func boundingBox(in region: CGRect? = nil, where predicate: (Pixel) -> Bool) -> CGRect? {
    let area = (region ?? bounds).intersection(bounds)
    let xs = Int((area.minX * scale).rounded(.down))..<Int((area.maxX * scale).rounded(.up))
    let ys = Int((area.minY * scale).rounded(.down))..<Int((area.maxY * scale).rounded(.up))
    var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
    for y in ys {
      for x in xs where predicate(pixel(x: x, y: y)) {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard minX <= maxX else { return nil }
    return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                  width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
  }
}
