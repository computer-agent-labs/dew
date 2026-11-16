import AppKit
import DewCore

/// What Settings › Pages & Links' add row keeps across rebuilds (`LinkRulesSection`'s `@State`): the match, the text
/// typed and the workspace picked.
@MainActor
final class TwinLinkRulesState {
  var match: LinkRule.Match = .contains
  var text = ""
  var workspaceID: UUID?
  /// The add field had the keys when a rule went in: the page builds this view again, and the new one takes them back
  /// (today's field is the same SwiftUI view, so it keeps them).
  var refocusAdd = false
}

/// Settings › Pages & Links' "Always open in" (DewCore/UI/Preferences/LinkRulesSection.swift), in the row's insets (14 ×
/// 10 pt): its title over its subtitle, "No rules yet…" while there are none, every rule edited in place (its match
/// menu at 105 pt, its text in a rounded field, →, its workspace menu at 170 pt, ✕; greyed with why under it when its
/// workspace is archived), then the row that adds one; 6 pt apart, the parts of a row 8 pt apart.
@MainActor
final class TwinLinkRulesView: NSView, NSTextFieldDelegate {
  private let app: AppState
  private let context: any CommandContext
  private let state: TwinLinkRulesState
  private let title = TwinLabel(labelWithString: "Always open in")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "Links that match a rule open in its workspace.")
  private let empty = TwinWrapLabel(wrappingLabelWithString: "No rules yet. Add one below, or switch on “Remember” in a link’s mini-window.")
  private var rules: [RuleRow] = []
  private let addMatch = NSPopUpButton(frame: .zero, pullsDown: false)
  private let addBox = NSView()
  private let addPrompt = TwinLabel(labelWithString: "A site or a link, like github.com/openclaw")
  private let addField = NSTextField()
  private let addArrow = TwinStillLayer()
  private let addWorkspace = NSPopUpButton(frame: .zero, pullsDown: false)
  private let addButton = NSButton(title: "Add", target: nil, action: nil)
  private var choices: [WorkspaceSummary] = []
  private var targets: [Target] = []
  private var tips: [TwinToolTip] = []

  init(app: AppState, context: any CommandContext, state: TwinLinkRulesState) {
    self.app = app
    self.context = context
    self.state = state
    super.init(frame: .zero)
    wantsLayer = true
    title.font = TwinSettings.titleFont
    title.textColor = .labelColor
    subtitle.font = TwinSettings.subtitleFont
    subtitle.textColor = TwinSettings.secondaryText
    empty.font = TwinSettings.subtitleFont
    empty.textColor = .secondaryLabelColor
    for view in [title, subtitle, empty] as [NSView] { addSubview(view) }

    choices = Self.choices(context)
    let archived = Dictionary(context.archivedWorkspaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let ruleList = context.linkRules
    empty.isHidden = !ruleList.isEmpty
    for rule in ruleList {
      let row = RuleRow(app: app, rule: rule, choices: choices, pausedIn: archived[rule.workspaceID], context: context)
      rules.append(row)
      addSubview(row)
    }

    // The add row.
    Self.matchMenu(addMatch, selected: state.match)
    addMatch.target = makeTarget { [weak self] in
      guard let self else { return }
      self.state.match = LinkRule.Match.allCases[self.addMatch.indexOfSelectedItem]
    }
    addMatch.action = #selector(Target.run)
    addBox.wantsLayer = true
    addBox.layer?.cornerRadius = 6
    addBox.layer?.cornerCurve = .continuous
    addPrompt.font = TwinSettings.titleFont
    addField.isBordered = false
    addField.isBezeled = false
    addField.drawsBackground = false
    addField.focusRingType = .none
    addField.font = TwinSettings.titleFont
    addField.stringValue = state.text
    addField.delegate = self
    addField.target = makeTarget { [weak self] in self?.add() }
    addField.action = #selector(Target.run)
    addField.setAccessibilityLabel("A site or a link")
    addField.setAccessibilityIdentifier("preferences.linkRules.new.text")
    addBox.addSubview(addPrompt)
    addBox.addSubview(addField)
    E2EViewFramesTwin.tag(addBox, "preferences.linkRules.new.text")
    tips.append(TwinToolTip(on: addBox, app: app, text: { "“Is exactly” wins over “contains”, then the longest text" }))
    layer?.addSublayer(addArrow)
    addWorkspace.addItems(withTitles: choices.map { IconText.titleWithIcon($0) })
    addWorkspace.target = makeTarget { [weak self] in
      guard let self, self.choices.indices.contains(self.addWorkspace.indexOfSelectedItem) else { return }
      self.state.workspaceID = self.choices[self.addWorkspace.indexOfSelectedItem].id
      self.updateAdd()
    }
    addWorkspace.action = #selector(Target.run)
    addButton.bezelStyle = .push
    addButton.target = makeTarget { [weak self] in self?.add() }
    addButton.action = #selector(Target.run)
    addButton.setAccessibilityIdentifier("preferences.linkRules.add")
    E2EViewFramesTwin.tag(addButton, "preferences.linkRules.add")
    for view in [addMatch, addBox, addWorkspace, addButton] as [NSView] { addSubview(view) }
    updateAdd()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, state.refocusAdd else { return }
    state.refocusAdd = false
    window.makeFirstResponder(addField)
  }

  /// The workspaces a rule can name: the open ones but incognito ones, then "Shared with me".
  static func choices(_ context: any CommandContext) -> [WorkspaceSummary] {
    let open = context.workspaces.filter { !$0.isPrivate }
    return open.filter { !$0.isSpecial } + open.filter(\.isSpecial)
  }

  static func matchMenu(_ popup: NSPopUpButton, selected: LinkRule.Match) {
    popup.addItems(withTitles: LinkRule.Match.allCases.map(\.title))
    popup.selectItem(at: LinkRule.Match.allCases.firstIndex(of: selected) ?? 0)
  }

  private var chosen: WorkspaceSummary? {
    state.workspaceID.flatMap { id in choices.first { $0.id == id } } ?? choices.first { $0.id == context.currentWorkspaceID } ?? choices.first
  }

  private func updateAdd() {
    if let chosen, let index = choices.firstIndex(where: { $0.id == chosen.id }) { addWorkspace.selectItem(at: index) }
    addPrompt.isHidden = !addField.stringValue.isEmpty
    addButton.isEnabled = !addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chosen != nil
  }

  func controlTextDidChange(_ notification: Notification) {
    state.text = addField.stringValue
    updateAdd()
  }

  private func add() {
    let trimmed = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let target = chosen else { return }
    state.text = ""
    state.refocusAdd = addField.currentEditor() != nil
    addField.stringValue = ""
    updateAdd()
    context.saveLinkRule(LinkRule(match: state.match, text: trimmed, workspaceID: target.id))
  }

  private func makeTarget(_ perform: @escaping () -> Void) -> Target {
    let t = Target(perform)
    targets.append(t)
    return t
  }

  // MARK: Layout

  private func textHeight(_ label: NSTextField, _ width: CGFloat) -> CGFloat {
    ceil(label.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  private var addHeight: CGFloat {
    max(24, addMatch.intrinsicContentSize.height, addWorkspace.intrinsicContentSize.height, addButton.intrinsicContentSize.height)
  }

  func height(width: CGFloat) -> CGFloat {
    let inner = width - 28
    var h = 10 + ceil(title.intrinsicContentSize.height) + 3 + textHeight(subtitle, inner)
    if !empty.isHidden { h += 6 + textHeight(empty, inner) }
    for row in rules { h += 6 + row.height(width: inner) }
    h += 6 + addHeight + 10
    return max(40, h)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let inner = bounds.width - 28
    var y: CGFloat = 10
    let t = title.intrinsicContentSize
    title.frame = CGRect(x: 14 - 2, y: y, width: t.width, height: ceil(t.height))
    y += ceil(t.height) + 3
    let sh = textHeight(subtitle, inner)
    subtitle.frame = CGRect(x: 14 - 2, y: y, width: inner + 4, height: sh)
    y += sh
    if !empty.isHidden {
      y += 6
      let eh = textHeight(empty, inner)
      empty.frame = CGRect(x: 14 - 2, y: y, width: inner + 4, height: eh)
      y += eh
    }
    for row in rules {
      y += 6
      let rh = row.height(width: inner)
      row.frame = CGRect(x: 14, y: y, width: inner, height: rh)
      y += rh
    }
    y += 6
    // The add row: the match menu, the field (24 pt, primary at 7 %, r6), →, the workspace menu, Add.
    let h = addHeight
    var x: CGFloat = 14
    func place(_ view: NSView, width: CGFloat) {
      let vh = min(h, view.intrinsicContentSize.height > 0 ? view.intrinsicContentSize.height : h)
      view.frame = CGRect(x: x, y: y + (h - vh) / 2, width: width, height: vh)
      x += width + 8
    }
    place(addMatch, width: 105)
    let arrow = TwinSymbols.image("arrow.right", pointSize: 13, color: .secondaryLabelColor, appearance: appearance,
                                  scale: window?.backingScaleFactor ?? 2)
    let arrowWidth = arrow?.size.width ?? 0
    let buttonWidth = addButton.intrinsicContentSize.width
    let fieldWidth = max(40, inner - (105 + 8) - (8 + arrowWidth + 8 + 170 + 8 + buttonWidth))
    addBox.frame = CGRect(x: x, y: y + (h - 24) / 2, width: fieldWidth, height: 24)
    addBox.layer?.backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
    addPrompt.textColor = NSColor.labelColor.withAlphaComponent(0.3)
    let ps = addPrompt.intrinsicContentSize
    addPrompt.frame = CGRect(x: 8 - 2, y: (24 - ps.height) / 2, width: min(ps.width, fieldWidth - 12), height: ps.height)
    let fh = addField.intrinsicContentSize.height
    addField.frame = CGRect(x: 8 - 2, y: (24 - fh) / 2, width: fieldWidth - 16 + 4, height: fh)
    x += fieldWidth + 8
    if let arrow {
      addArrow.contents = arrow.image
      addArrow.contentsScale = arrow.scale
      addArrow.frame = CGRect(x: x, y: y + (h - arrow.size.height) / 2, width: arrow.size.width, height: arrow.size.height)
    }
    x += arrowWidth + 8
    place(addWorkspace, width: 170)
    place(addButton, width: buttonWidth)
  }

  /// A control's action as a closure.
  final class Target: NSObject {
    let perform: () -> Void
    init(_ perform: @escaping () -> Void) { self.perform = perform }
    @objc func run() { perform() }
  }

  /// One rule, edited in place (`LinkRuleRow`): its text saved on ↩ or when the field loses focus (emptied, it comes
  /// back). Paused: the row at 50 %, and under it 2 pt down "Paused: … is archived…" (caption, secondary).
  final class RuleRow: NSView, NSTextFieldDelegate {
    private let rule: LinkRule
    private let context: any CommandContext
    private let match = NSPopUpButton(frame: .zero, pullsDown: false)
    private let field = NSTextField()
    private let arrow = TwinStillLayer()
    private let workspace = NSPopUpButton(frame: .zero, pullsDown: false)
    private let remove = TwinStillLayer()
    private let removeHit = NSView()
    private let line = NSView()
    private let paused: TwinWrapLabel?
    private let ids: [UUID]
    private var targets: [Target] = []
    private var tip: TwinToolTip?

    init(app: AppState, rule: LinkRule, choices: [WorkspaceSummary], pausedIn: WorkspaceSummary?, context: any CommandContext) {
      self.rule = rule
      self.context = context
      var titles = choices.map { IconText.titleWithIcon($0) }
      var ids = choices.map(\.id)
      if let pausedIn {
        titles.append("\(IconText.titleWithIcon(pausedIn)) (archived)")
        ids.append(pausedIn.id)
      }
      self.ids = ids
      if let pausedIn {
        let label = TwinWrapLabel(wrappingLabelWithString: "Paused: \(IconText.titleWithIcon(pausedIn)) is archived. Bring it back and this rule works again.")
        label.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityIdentifier("preferences.linkRules.paused.\(rule.text)")
        E2EViewFramesTwin.tag(label, "preferences.linkRules.paused.\(rule.text)")
        paused = label
      } else {
        paused = nil
      }
      super.init(frame: .zero)
      wantsLayer = true
      line.wantsLayer = true
      line.alphaValue = pausedIn == nil ? 1 : 0.5
      TwinLinkRulesView.matchMenu(match, selected: rule.match)
      let matchTarget = Target { [weak self] in
        guard let self else { return }
        var edited = self.rule
        edited.match = LinkRule.Match.allCases[self.match.indexOfSelectedItem]
        self.context.updateLinkRule(edited)
      }
      targets.append(matchTarget)
      match.target = matchTarget
      match.action = #selector(Target.run)
      field.bezelStyle = .roundedBezel
      field.isBezeled = true
      field.font = TwinSettings.titleFont
      field.stringValue = rule.text
      field.delegate = self
      field.setAccessibilityIdentifier("preferences.linkRules.text.\(rule.text)")
      E2EViewFramesTwin.tag(field, "preferences.linkRules.text.\(rule.text)")
      // Found again by the rule, not its text, when the list is made again while it's typed in (TwinKeptSettingsRow):
      // the typing comes back to the rebuilt field, unsaved until its editing ends.
      field.identifier = NSUserInterfaceItemIdentifier("preferences.linkRules.field.\(rule.id.uuidString)")
      workspace.addItems(withTitles: titles)
      if let index = ids.firstIndex(of: rule.workspaceID) { workspace.selectItem(at: index) }
      let workspaceTarget = Target { [weak self] in
        guard let self, self.ids.indices.contains(self.workspace.indexOfSelectedItem) else { return }
        var edited = self.rule
        edited.workspaceID = self.ids[self.workspace.indexOfSelectedItem]
        self.context.updateLinkRule(edited)
      }
      targets.append(workspaceTarget)
      workspace.target = workspaceTarget
      workspace.action = #selector(Target.run)
      removeHit.setAccessibilityElement(true)
      removeHit.setAccessibilityRole(.button)
      removeHit.setAccessibilityLabel("Remove this rule")
      removeHit.setAccessibilityIdentifier("preferences.linkRules.remove.\(rule.text)")
      E2EViewFramesTwin.tag(removeHit, "preferences.linkRules.remove.\(rule.text)")
      tip = TwinToolTip(on: removeHit, app: app, text: { "Remove this rule" })
      TwinPointer.button(removeHit)
      line.layer?.addSublayer(arrow)
      line.layer?.addSublayer(remove)
      for view in [match, field, workspace, removeHit] as [NSView] { line.addSubview(view) }
      addSubview(line)
      if let paused { addSubview(paused) }
      E2EViewFramesTwin.tag(self, "preferences.linkRules.row.\(rule.text)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var lineHeight: CGFloat {
      max(field.intrinsicContentSize.height, match.intrinsicContentSize.height, workspace.intrinsicContentSize.height)
    }

    func height(width: CGFloat) -> CGFloat {
      var h = lineHeight
      if let paused { h += 2 + ceil(paused.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height) }
      return h
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let h = lineHeight
      line.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
      let arrowImage = TwinSymbols.image("arrow.right", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale)
      let removeImage = TwinSymbols.image("xmark.circle.fill", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale)
      let arrowWidth = arrowImage?.size.width ?? 0, removeWidth = removeImage?.size.width ?? 0
      func center(_ view: NSView, x: CGFloat, width: CGFloat) {
        let vh = view.intrinsicContentSize.height
        view.frame = CGRect(x: x, y: (h - vh) / 2, width: width, height: vh)
      }
      var x: CGFloat = 0
      center(match, x: x, width: 105)
      x += 105 + 8
      let fieldWidth = max(40, bounds.width - x - (8 + arrowWidth + 8 + 170 + 8 + removeWidth))
      center(field, x: x, width: fieldWidth)
      x += fieldWidth + 8
      if let arrowImage {
        arrow.contents = arrowImage.image
        arrow.contentsScale = arrowImage.scale
        arrow.frame = CGRect(x: x, y: (h - arrowImage.size.height) / 2, width: arrowWidth, height: arrowImage.size.height)
      }
      x += arrowWidth + 8
      center(workspace, x: x, width: 170)
      x += 170 + 8
      if let removeImage {
        remove.contents = removeImage.image
        remove.contentsScale = removeImage.scale
        remove.frame = CGRect(x: x, y: (h - removeImage.size.height) / 2, width: removeWidth, height: removeImage.size.height)
        removeHit.frame = remove.frame
      }
      if let paused {
        let ph = ceil(paused.sizeThatFits(NSSize(width: bounds.width + 4, height: .greatestFiniteMagnitude)).height)
        paused.frame = CGRect(x: -2, y: h + 2, width: bounds.width + 4, height: ph)
      }
    }

    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      let p = convert(event.locationInWindow, from: nil)
      if removeHit.frame.contains(p), line.alphaValue > 0 { context.removeLinkRule(id: rule.id) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === removeHit ? self : hit
    }

    func controlTextDidEndEditing(_ notification: Notification) { commit() }

    private func commit() {
      let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { field.stringValue = rule.text; return }
      guard trimmed != rule.text else { return }
      var edited = rule
      edited.text = trimmed
      context.updateLinkRule(edited)
    }
  }
}

/// Settings › Pages & Links' "Apps that open without asking" (`AppsOpenedWithoutAskingRows`), in the row's insets: its
/// title over its subtitle, then each app (its icon at 18 pt, its name, Remove at the end), 8 pt apart.
@MainActor
final class TwinAppsOpenedWithoutAskingView: NSView {
  private let context: any CommandContext
  private let changed: () -> Void
  private let title = TwinLabel(labelWithString: "Apps that open without asking")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "")
  private var rows: [(icon: NSImageView, name: TwinLabel, remove: NSButton)] = []
  private var targets: [TwinLinkRulesView.Target] = []

  init(context: any CommandContext, changed: @escaping () -> Void) {
    self.context = context
    self.changed = changed
    super.init(frame: .zero)
    title.font = TwinSettings.titleFont
    title.textColor = .labelColor
    subtitle.font = TwinSettings.subtitleFont
    subtitle.textColor = TwinSettings.secondaryText
    addSubview(title)
    addSubview(subtitle)
    let apps = context.appsOpenedWithoutAsking
    subtitle.stringValue = apps.isEmpty ? "None yet: tick “Always allow” when a page asks to open an app." : "Remove an app to be asked again."
    for id in apps {
      let icon = NSImageView(image: Self.icon(id))
      icon.imageScaling = .scaleProportionallyUpOrDown
      let name = TwinLabel(labelWithString: Self.name(id))
      name.font = .systemFont(ofSize: 13)
      name.textColor = .labelColor
      let remove = NSButton(title: "Remove", target: nil, action: nil)
      remove.bezelStyle = .push
      let target = TwinLinkRulesView.Target { [weak self] in
        guard let self else { return }
        self.context.appsOpenedWithoutAsking.removeAll { $0 == id }
        self.changed()
      }
      targets.append(target)
      remove.target = target
      remove.action = #selector(TwinLinkRulesView.Target.run)
      remove.setAccessibilityIdentifier("preferences.externalLinks.removeApp.\(id)")
      E2EViewFramesTwin.tag(remove, "preferences.externalLinks.removeApp.\(id)")
      for view in [icon, name, remove] as [NSView] { addSubview(view) }
      rows.append((icon, name, remove))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private static func appURL(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

  static func name(_ id: String) -> String {
    appURL(id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
  }

  static func icon(_ id: String) -> NSImage {
    appURL(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
  }

  private func rowHeight(_ row: (icon: NSImageView, name: TwinLabel, remove: NSButton)) -> CGFloat {
    max(18, ceil(row.name.intrinsicContentSize.height), row.remove.intrinsicContentSize.height)
  }

  private func subtitleHeight(_ inner: CGFloat) -> CGFloat {
    ceil(subtitle.sizeThatFits(NSSize(width: inner + 4, height: .greatestFiniteMagnitude)).height)
  }

  func height(width: CGFloat) -> CGFloat {
    let inner = width - 28
    var h = 10 + ceil(title.intrinsicContentSize.height) + 3 + subtitleHeight(inner)
    for row in rows { h += 8 + rowHeight(row) }
    return max(40, h + 10)
  }

  override func layout() {
    super.layout()
    let inner = bounds.width - 28
    var y: CGFloat = 10
    let t = title.intrinsicContentSize
    title.frame = CGRect(x: 14 - 2, y: y, width: t.width, height: ceil(t.height))
    y += ceil(t.height) + 3
    let sh = subtitleHeight(inner)
    subtitle.frame = CGRect(x: 14 - 2, y: y, width: inner + 4, height: sh)
    y += sh
    for row in rows {
      y += 8
      let h = rowHeight(row)
      row.icon.frame = CGRect(x: 14, y: y + (h - 18) / 2, width: 18, height: 18)
      let n = row.name.intrinsicContentSize
      let r = row.remove.intrinsicContentSize
      row.remove.frame = CGRect(x: 14 + inner - r.width, y: y + (h - r.height) / 2, width: r.width, height: r.height)
      row.name.frame = CGRect(x: 14 + 18 + 8 - 2, y: y + (h - n.height) / 2, width: min(n.width, row.remove.frame.minX - 8 - (14 + 18 + 8 - 2)), height: n.height)
      y += h
    }
  }
}
