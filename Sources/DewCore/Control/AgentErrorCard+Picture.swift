import AppKit

extension AgentErrorCard.Readout {
  /// The page area's colours the card is drawn in (`ErrorPageView`'s / `TwinErrorPage`'s): the palette's background
  /// and the main button's accent.
  public struct Colours {
    public var background: NSColor
    public var accent: NSColor
    public init(background: NSColor, accent: NSColor) { self.background = background; self.accent = accent }
  }

  /// A picture of the card for `dew screenshot --page` (and Dew Agent's screenshot tool), in the page's place: what's under
  /// it is never drawn. The card's layout and look (its icon, the title, the text, its own button in the accent and the
  /// others quiet: a certificate warning's Continue anyway, Open in Chromium…), drawn here rather than captured, so
  /// it's the same for a page in no window and on both engines. `size` in points; text colours as `appearance` gives
  /// them.
  public func picture(size: CGSize, scale: CGFloat = 2, appearance: NSAppearance, colours: Colours) -> CGImage? {
    var image: CGImage?
    appearance.performAsCurrentDrawingAppearance { image = draw(size: size, scale: scale, colours: colours) }
    return image
  }

  private func draw(size: CGSize, scale: CGFloat, colours: Colours) -> CGImage? {
    let width = max(Int((size.width * scale).rounded()), 1), height = max(Int((size.height * scale).rounded()), 1)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    defer { NSGraphicsContext.current = previous }

    let background = colours.background
    let primary = NSColor.labelColor
    let secondary = NSColor.secondaryLabelColor
    background.setFill()
    CGRect(origin: .zero, size: size).fill()

    let centred = NSMutableParagraphStyle()
    centred.alignment = .center
    func attributed(_ text: String, _ font: NSFont, _ colour: NSColor) -> NSAttributedString {
      NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: centred])
    }
    let column = min(600, max(size.width - 48, 1))
    func measured(_ text: NSAttributedString) -> CGFloat {
      ceil(text.boundingRect(with: CGSize(width: column, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
    }
    let icon = attributed(self.icon, .systemFont(ofSize: 50), primary)
    let title = attributed(self.title, .boldSystemFont(ofSize: 28), primary)
    let text = attributed(self.text, .systemFont(ofSize: 15, weight: .light), secondary)
    // The card's buttons: not "Wait" (a readout's way while it loads again, not a button). One set, as the card's
    // (`ErrorCardView`'s `ContentNavigationButton`s): every button as wide as the widest, a 12 pt medium label with 8 pt
    // padding.
    let shown = waysOut.filter { $0.command != "dew wait" }
    let labels = shown.enumerated().map { pair in
      attributed(pair.element.button, .systemFont(ofSize: 12, weight: .medium), pair.offset == 0 ? .white : secondary)
    }
    let buttonPadding: CGFloat = 8
    let buttonHeight = (labels.map { ceil($0.size().height) }.max() ?? 0) + buttonPadding * 2
    let buttonWidth = (labels.map { ceil($0.size().width) }.max() ?? 0) + buttonPadding * 2
    let buttons = labels.count
    let total = 55 + 25 + measured(title) + 10 + measured(text) + 25 + CGFloat(buttons) * buttonHeight + CGFloat(max(buttons - 1, 0)) * 10
    // From the top, the card centred in the page (Core Graphics' origin is at the bottom).
    var top = size.height - max((size.height - total) / 2, 12)
    func place(_ string: NSAttributedString, height h: CGFloat) {
      string.draw(with: CGRect(x: (size.width - column) / 2, y: top - h, width: column, height: h), options: [.usesLineFragmentOrigin])
      top -= h
    }
    place(icon, height: 55)
    top -= 25
    place(title, height: measured(title))
    top -= 10
    place(text, height: measured(text))
    top -= 25
    for (index, label) in labels.enumerated() {
      let labelSize = label.size()
      let frame = CGRect(x: (size.width - buttonWidth) / 2, y: top - buttonHeight, width: buttonWidth, height: buttonHeight)
      // Its own button in the accent; the others quiet, on a shade of the background (`.cancelOn(background)`).
      (index == 0 ? colours.accent : background.blended(withFraction: 0.06, of: .labelColor) ?? background).setFill()
      NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
      label.draw(at: CGPoint(x: frame.midX - labelSize.width / 2, y: frame.midY - labelSize.height / 2))
      top -= buttonHeight + 10
    }
    return context.makeImage()
  }
}
