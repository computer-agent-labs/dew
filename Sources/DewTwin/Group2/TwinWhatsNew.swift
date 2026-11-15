import AppKit
import DewCore

/// "What's new in 0.0.4" (Updates/WhatsNewModalView.swift's `WhatsNewModalView`, on the twin's modal card): one line per
/// change, grouped by version when several updates are shown at once; it opens with what the person reported that these
/// releases fixed ("Fixed what you reported", "Added what you suggested": `DewFixedReports`), from their reports (looked at
/// again as it shows). Notes are inline markdown (`code`, **bold**, *italic*); a list taller than 320 pt scrolls, and fades
/// at the bottom (28 pt) until it's scrolled to the end. Got it (Return) and Esc close it.
/// The build What's new compares fixed reports with (WhatsNewModalView.swift's `WhatsNewModalView.currentBuild`; E2E sets
/// it): the twin's `TwinWhatsNew.currentBuild`.
@MainActor
enum WhatsNewModalView {
  static var currentBuild: () -> Int? {
    get { TwinWhatsNew.currentBuild }
    set { TwinWhatsNew.currentBuild = newValue }
  }
}

@MainActor
enum TwinWhatsNew {
  /// This app's build (E2E gives a development build, which has none, a published one's).
  static var currentBuild: () -> Int? = { AppVersion.build() }

  static func view(app: AppState, releases: [WhatsNewHistory.Release], since: Int?, reports: ReportsStore?, dismiss: @escaping () -> Void) -> NSView {
    let title = releases.first.map { "What's new in \($0.version)" }
      ?? "What's new in \(AppVersion.display().split(separator: " ").first.map(String.init) ?? "Dew")"
    let list = List(app: app, releases: releases, since: since, reports: reports, dismiss: dismiss)
    let card = TwinPromptCard(app: app, title: title, icon: "sparkles", text: nil,
                              buttons: [TwinPromptCard.Button(title: "Got it", role: .mainAction, action: dismiss)], content: list,
                              identifier: "modal.whatsNew")
    list.card = card
    Task { await reports?.refresh() }
    return card
  }

  /// A note as inline markdown: whitespace kept, no blocks, links shown as their text (not clickable), `code` in the
  /// monospaced font on a faint highlight (primary at 9 %). A note that doesn't parse shows as written.
  static func rendered(_ note: String, font: NSFont, appearance: NSAppearance) -> NSAttributedString {
    // Lines broken as SwiftUI's Text breaks them. TwinWrapLabel's own strategy doesn't reach an attributed string with no
    // paragraph style (measured on macOS 27: it breaks greedily), so the notes carry one.
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakStrategy = .standard
    let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard let parsed = try? AttributedString(markdown: note, options: options) else { return NSAttributedString(string: note, attributes: base) }
    let out = NSMutableAttributedString()
    for run in parsed.runs {
      let text = String(parsed[run.range].characters)
      var attributes = base
      let intent = run.inlinePresentationIntent ?? []
      var traits: NSFontTraitMask = []
      if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
      if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
      if intent.contains(.code) {
        attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: traits.contains(.boldFontMask) ? .bold : .regular)
        attributes[.backgroundColor] = NSColor.labelColor.opacity(0.09).cgColor(in: appearance).nsColor
      } else if !traits.isEmpty {
        attributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: traits)
      }
      if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      out.append(NSAttributedString(string: text, attributes: attributes))
    }
    return out
  }

  /// The card's content: the sections and the releases, 14 pt apart, scrolling past 320 pt with the bottom fade.
  final class List: NSView {
    weak var card: NSView?
    private let app: AppState
    private let releases: [WhatsNewHistory.Release]
    private let since: Int?
    private let reports: ReportsStore?
    private let dismiss: () -> Void
    private let scroll = NSScrollView()
    private let stack = TwinCappedScroll.Stack()
    private let fade = TwinStillGradientLayer()
    private var moreBelow = false
    private var observation: TwinObservation?
    private var monitor: Any?
    static let cap: CGFloat = 320

    init(app: AppState, releases: [WhatsNewHistory.Release], since: Int?, reports: ReportsStore?, dismiss: @escaping () -> Void) {
      self.app = app
      self.releases = releases
      self.since = since
      self.reports = reports
      self.dismiss = dismiss
      super.init(frame: CGRect(x: 0, y: 0, width: TwinPromptCard.width - 40, height: 1))
      wantsLayer = true
      stack.spacing = 14
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.scrollerStyle = .overlay
      scroll.documentView = stack
      scroll.wantsLayer = true
      scroll.contentView.postsBoundsChangedNotifications = true
      addSubview(scroll)
      NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
      observation = TwinObservation(read: { [weak self] in _ = self?.reports?.reports }, changed: { [weak self] _ in self?.rebuild() })
      rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var width: CGFloat { TwinPromptCard.width - 40 }

    override var fittingSize: NSSize {
      NSSize(width: width, height: min(Self.cap, max(1, stack.height(for: width))))
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      guard window != nil else {
        // `.onDisappear { reports?.quietFixes = nil }`.
        reports?.quietFixes = nil
        return
      }
      // Close (Esc), as Got it.
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, event.window === self.window, event.matches(keyCapTokens: ["esc"]) else { return event }
        self.dismiss()
        return nil
      }
    }

    private func rebuild() {
      let fixed = DewFixedReports.shown(reports?.reports ?? [], after: since ?? (releases.map(\.build).min().map { $0 - 1 }),
                                        currentBuild: TwinWhatsNew.currentBuild())
      var rows: [NSView] = []
      if !fixed.problems.isEmpty { rows.append(Section(app: app, title: "Fixed what you reported", lines: fixed.problems.map(\.fixedLine), id: "whatsNew.fixed")) }
      if !fixed.ideas.isEmpty { rows.append(Section(app: app, title: "Added what you suggested", lines: fixed.ideas.map(\.fixedLine), id: "whatsNew.added")) }
      for release in releases {
        rows.append(Release(release: release, showsVersion: releases.count > 1 || !fixed.isEmpty))
      }
      stack.rows = rows
      needsLayout = true
      card?.needsLayout = true
      card?.superview?.needsLayout = true
    }

    @objc private func scrolled() { updateFade(animated: true) }

    override func layout() {
      super.layout()
      scroll.frame = bounds
      let h = stack.height(for: bounds.width)
      stack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(h, bounds.height))
      updateFade(animated: false)
    }

    /// More of the list below what shows: the bottom 28 pt fade out (0.15 s ease out).
    private func updateFade(animated: Bool) {
      let clip = scroll.contentView.bounds
      let below = clip.maxY < stack.height(for: bounds.width) - 1
      let changed = below != moreBelow
      moreBelow = below
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fade.frame = bounds
      fade.startPoint = CGPoint(x: 0.5, y: 0)
      fade.endPoint = CGPoint(x: 0.5, y: 1)
      let edge = Double(28 / max(1, bounds.height))
      fade.locations = [0, NSNumber(value: 1 - edge), 1]
      scroll.layer?.mask = fade
      CATransaction.commit()
      let colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.black.withAlphaComponent(below ? 0 : 1).cgColor]
      TwinLayerMotion.replace(fade, "colors", to: colors, animation: animated && changed ? AnimationPolicy.app(.easeOut(duration: 0.15)) : nil)
    }

    /// "Fixed what you reported": its title (body semibold), then a line per report with a check in the accent (caption).
    final class Section: NSView, TwinDialogContent {
      private let title: NSTextField
      private var lines: [NSTextField] = []
      private var checks: [CALayer] = []
      private let app: AppState
      /// The accent as last read (layout reads this copy).
      private var accent: NSColor
      private var accentObservation: TwinObservation?
      init(app: AppState, title: String, lines: [String], id: String) {
        self.app = app
        self.title = TwinLabel(labelWithString: title)
        accent = app.palette.accent
        super.init(frame: .zero)
        accentObservation = TwinObservation(value: { [weak app] in app?.palette.accent }, changed: { [weak self] _ in
          guard let self else { return }
          self.accent = self.app.palette.accent
          self.needsLayout = true
        })
        wantsLayer = true
        self.title.font = .systemFont(ofSize: 13, weight: .semibold)
        addSubview(self.title)
        for line in lines {
          let label = TwinWrapLabel(wrappingLabelWithString: line)
          label.font = .systemFont(ofSize: 13)
          label.isSelectable = false
          addSubview(label)
          self.lines.append(label)
          let check = TwinStillLayer()
          check.actions = ["contents": NSNull(), "frame": NSNull()]
          layer?.addSublayer(check)
          checks.append(check)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(([title] + lines).joined(separator: ", "))
        setAccessibilityIdentifier(id)
        E2EViewFramesTwin.tag(self, id)
      }
      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }
      override var isFlipped: Bool { true }
      private var indent: CGFloat { 11 + 6 }
      func height(for width: CGFloat, available: CGFloat) -> CGFloat {
        var h = ceil(title.intrinsicContentSize.height)
        for label in lines {
          label.preferredMaxLayoutWidth = width - indent
          h += 6 + ceil(label.intrinsicContentSize.height)
        }
        return h
      }
      override func layout() {
        super.layout()
        let appearance = effectiveAppearance
        let ts = title.intrinsicContentSize
        title.frame = CGRect(x: -2, y: 0, width: ts.width, height: ts.height)
        var y = ceil(ts.height)
        for (label, check) in zip(lines, checks) {
          y += 6
          label.preferredMaxLayoutWidth = bounds.width - indent
          let s = label.intrinsicContentSize
          label.frame = CGRect(x: indent - 2, y: y, width: bounds.width - indent + 4, height: ceil(s.height))
          if let image = TwinSymbols.image("checkmark.circle.fill", pointSize: 10, color: accent, appearance: appearance,
                                           scale: window?.backingScaleFactor ?? 2) {
            check.contents = image.image
            check.contentsScale = image.scale
            // On the first line's baseline.
            check.frame = CGRect(x: 0, y: y + (16 - image.size.height) / 2, width: image.size.width, height: image.size.height)
          }
          y += ceil(s.height)
        }
      }
    }

    /// A release: its version (body semibold) when several show, then "•" (secondary) and each note, 6 pt apart.
    final class Release: NSView, TwinDialogContent {
      private let version: NSTextField
      private let showsVersion: Bool
      private var notes: [NSTextField] = []
      private var bullets: [NSTextField] = []
      private let raw: [String]
      init(release: WhatsNewHistory.Release, showsVersion: Bool) {
        self.showsVersion = showsVersion
        version = TwinLabel(labelWithString: release.version)
        raw = release.notes
        super.init(frame: .zero)
        version.font = .systemFont(ofSize: 13, weight: .semibold)
        version.isHidden = !showsVersion
        addSubview(version)
        for _ in release.notes {
          let bullet = TwinLabel(labelWithString: "•")
          bullet.font = .systemFont(ofSize: 13)
          bullet.textColor = .secondaryLabelColor
          addSubview(bullet)
          bullets.append(bullet)
          let label = TwinWrapLabel(wrappingLabelWithString: "")
          label.isSelectable = false
          addSubview(label)
          notes.append(label)
        }
      }
      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }
      override var isFlipped: Bool { true }
      // The "•" at its text's width on the pixel grid, as SwiftUI lays it out (6.06 pt is 6.5 at 2×), then the 6 pt spacing;
      // worked out once per scale (before the list is in a window: the main screen's).
      private var measuredIndent: (scale: CGFloat, indent: CGFloat)?
      private var indent: CGFloat {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if let measuredIndent, measuredIndent.scale == scale { return measuredIndent.indent }
        let font = bullets.first?.font ?? .systemFont(ofSize: 13)
        let width = NSAttributedString(string: "•", attributes: [.font: font]).size().width
        let indent = ceil(width * scale) / scale + 6
        measuredIndent = (scale, indent)
        return indent
      }
      // Another display's scale: the indent, and with it the notes' wrapping and height, again.
      override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
        superview?.needsLayout = true
      }
      private func fill() {
        for (label, note) in zip(notes, raw) where label.attributedStringValue.length == 0 {
          label.attributedStringValue = TwinWhatsNew.rendered(note, font: .systemFont(ofSize: 13), appearance: effectiveAppearance)
        }
      }
      func height(for width: CGFloat, available: CGFloat) -> CGFloat {
        fill()
        var h: CGFloat = showsVersion ? ceil(version.intrinsicContentSize.height) : 0
        for (index, label) in notes.enumerated() {
          label.preferredMaxLayoutWidth = width - indent
          h += (index > 0 || showsVersion ? 6 : 0) + ceil(label.intrinsicContentSize.height)
        }
        return h
      }
      override func layout() {
        super.layout()
        fill()
        var y: CGFloat = 0
        if showsVersion {
          let vs = version.intrinsicContentSize
          version.frame = CGRect(x: -2, y: 0, width: vs.width, height: vs.height)
          y = ceil(vs.height)
        }
        for (index, (label, bullet)) in zip(notes, bullets).enumerated() {
          if index > 0 || showsVersion { y += 6 }
          let bs = bullet.intrinsicContentSize
          bullet.frame = CGRect(x: -2, y: y, width: bs.width, height: bs.height)
          label.preferredMaxLayoutWidth = bounds.width - indent
          let s = label.intrinsicContentSize
          label.frame = CGRect(x: indent - 2, y: y, width: bounds.width - indent + 4, height: ceil(s.height))
          y += ceil(s.height)
        }
      }
    }
  }
}

private extension CGColor {
  var nsColor: NSColor { NSColor(cgColor: self) ?? .clear }
}
