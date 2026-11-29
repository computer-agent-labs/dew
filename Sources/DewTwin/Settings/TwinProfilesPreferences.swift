import AppKit
import DewCore

/// Settings › Profiles (Profiles/ProfilesPreferencesView.swift, in AppKit): a grey note, then the profiles (390 pt) beside
/// every workspace with its profile, 24 pt apart, each list a 180 pt card that scrolls; then what a profile keeps apart.
/// A profile's row: its badge (26 pt), name (medium, "Default" chip) over how many workspaces and applets (caption,
/// grey), up to four of its workspaces' icons and its ⋯ menu (rename, colour, use for new workspaces, delete). A double
/// click on the name renames it in place.
///
/// Tooltips: the "Default" chip's ("New workspaces start in this profile") and each workspace icon's name.
@MainActor
final class TwinProfilesPage: NSView, NSTextFieldDelegate {
  private let app: AppState
  private let env: CommandEnvironment
  private let scroll = NSScrollView()
  private let column = TwinSettingsPage.Flipped()
  private let intro = TwinWrapLabel(wrappingLabelWithString: "")
  private let profilesLabel = TwinLabel(labelWithString: "Profiles")
  private let workspacesLabel = TwinLabel(labelWithString: "Workspaces")
  private let newProfile = TwinStandardButton()
  private let newIcon = TwinStillLayer()
  private let newLabel = TwinLabel(labelWithString: "New Profile")
  private let profilesCard = TwinScrollingCard()
  private let workspacesCard = TwinScrollingCard()
  private let notes: [(icon: String, text: String)] = [
    ("person.2.circle", "Separate in each profile: cookies and sign-ins, site data, pinned pages, and what extensions are signed in to."),
    ("square.on.square", "The same in every profile: history, saved passwords, and the extensions you install."),
  ]
  private var noteLabels: [NSTextField] = []
  private var noteIcons: [CALayer] = []
  private var observation: TwinObservation?
  /// The profile being renamed, and its field.
  private var renaming: UUID?
  private var nameField: NSTextField?

  private var library: BrowserLibrary { app.library }

  init(app: AppState, env: CommandEnvironment) {
    self.app = app
    self.env = env
    super.init(frame: .zero)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.documentView = column
    addSubview(scroll)
    intro.font = TwinSettings.subtitleFont
    intro.stringValue = "Each profile has its own cookies and sign-ins. Workspaces on the same profile share them, so workspaces on two profiles can be signed in to two accounts of the same site."
    column.addSubview(intro)
    for label in [profilesLabel, workspacesLabel] {
      label.font = TwinSettings.groupLabelFont
      column.addSubview(label)
    }
    newLabel.font = TwinSettings.titleFont
    newProfile.content.addSubview(newLabel)
    newProfile.content.wantsLayer = true
    newIcon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    newProfile.content.layer?.addSublayer(newIcon)
    newProfile.action = { [weak self] in self?.createProfile() }
    newProfile.setAccessibilityLabel("New Profile")
    newProfile.setAccessibilityIdentifier("preferences.profiles.new")
    E2EViewFramesTwin.tag(newProfile, "preferences.profiles.new")
    column.addSubview(newProfile)
    column.addSubview(profilesCard)
    column.addSubview(workspacesCard)
    for note in notes {
      let label = TwinWrapLabel(wrappingLabelWithString: note.text)
      label.font = TwinSettings.subtitleFont
      column.addSubview(label)
      noteLabels.append(label)
      let icon = TwinStillLayer()
      icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      column.wantsLayer = true
      column.layer?.addSublayer(icon)
      noteIcons.append(icon)
    }
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.rebuild() })
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func readState() {
    _ = library.profiles
    _ = library.defaultProfileID
    for ws in library.profileListedWorkspaces {
      _ = ws.displayTitle
      _ = ws.workspaceIcon
      _ = library.profile(of: ws)
    }
    for p in library.profiles { _ = library.applets(in: AppletScope(profileID: p.id)).count }
  }

  // MARK: Rows

  /// The name field is moving to a rebuilt row: its editing ending then isn't the person's (no rename).
  private var movingField = false

  private func rebuild() {
    // A rebuild while the new name is typed (the library changing under it: a new profile's later writes) moves the field
    // to the new row, which ends its editing: that ended the rename at once, and the field went. Today's TextField keeps
    // its focus across updates, so the field keeps its keys and its selection here.
    let editor = nameField?.currentEditor() as? NSTextView
    let selection = editor?.selectedRange()
    movingField = editor != nil
    defer { movingField = false }
    let profiles = library.profiles
    profilesCard.setRows(profiles.map { profile in
      let workspaces = library.profileListedWorkspaces(onProfile: profile.id)
      let row = TwinProfileRow(app: app, profile: profile, workspaces: workspaces, summary: summary(workspaces, profile: profile),
                               isDefault: profile.id == library.defaultProfileID, menu: { [weak self] in self?.menuItems(profile) ?? [] },
                               rename: { [weak self] in self?.startRenaming(profile) })
      if renaming == profile.id { row.showField(field(for: profile)) }
      return row
    })
    // The profile being renamed lost its row (deleted elsewhere): today's field goes with the row, its focus ends and the
    // rename with it (`commitRename` on a profile that's gone does nothing). Its editing ended while it moved, which isn't
    // a commit here, so the rename is dropped now rather than left set with no field.
    if let id = renaming, !profiles.contains(where: { $0.id == id }) {
      renaming = nil
      nameField = nil
    }
    workspacesCard.setRows(library.profileListedWorkspaces.map { TwinProfileWorkspaceRow(app: app, workspace: $0) })
    needsLayout = true
    if editor != nil, let field = nameField, let window = field.window, field.currentEditor() == nil {
      window.makeFirstResponder(field)
      if let selection, let again = field.currentEditor() as? NSTextView { again.setSelectedRange(selection) }
    }
  }

  private func summary(_ workspaces: [Workspace], profile: BrowserProfile) -> String {
    let applets = library.applets(in: AppletScope(profileID: profile.id)).count
    let w = workspaces.count
    var parts = [workspaces.isEmpty ? "No workspaces" : "\(w) \(w == 1 ? "workspace" : "workspaces")"]
    if applets > 0 { parts.append("\(applets) \(applets == 1 ? "pinned page" : "pinned pages")") }
    return parts.joined(separator: " · ")
  }

  private func menuItems(_ profile: BrowserProfile) -> [DewMenuItem] {
    let actions = app.actions
    let isDefault = profile.id == library.defaultProfileID
    var items: [DewMenuItem] = [
      .button("Rename") { [weak self] in self?.startRenaming(profile) },
      .menu("Color", ProfileColor.allCases.map { color in
        .button(color.title, checked: color == profile.color) { actions.setProfileColor(profile.id, to: color) }
      }),
      .button(isDefault ? "Default for New Workspaces" : "Use for New Workspaces", checked: isDefault, enabled: !isDefault) {
        actions.setDefaultProfile(profile.id)
      },
    ]
    if !profile.isPersonal {
      items += [.divider, .button("Delete Profile", role: .destructive) { [weak self] in self?.confirmDelete(profile) }]
    }
    return items
  }

  // MARK: Renaming

  private func field(for profile: BrowserProfile) -> NSTextField {
    if let nameField { return nameField }
    let field = NSTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 13, weight: .medium)
    field.placeholderString = "Profile name"
    field.stringValue = profile.name
    field.delegate = self
    TwinAccessibility.setIdentifier("preferences.profiles.name", on: field)
    nameField = field
    DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
    return field
  }

  private func createProfile() {
    let profile = app.actions.createProfile(name: "New Profile")
    startRenaming(profile)
  }

  private func startRenaming(_ profile: BrowserProfile) {
    commitRename()
    renaming = profile.id
    nameField = nil
    rebuild()
  }

  private func commitRename() {
    guard let id = renaming else { return }
    let name = nameField?.stringValue ?? ""
    renaming = nil
    nameField = nil
    app.actions.renameProfile(id, to: name)
    rebuild()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.insertNewline(_:)) {
      commitRename()
      return true
    }
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      renaming = nil
      nameField = nil
      rebuild()
      return true
    }
    return false
  }

  /// Leaving the field keeps what's typed.
  func controlTextDidEndEditing(_ obj: Notification) {
    guard renaming != nil, !movingField else { return }
    commitRename()
  }

  /// Deleting can't be undone: the dialog says where its workspaces go and that its sign-ins are lost, then Settings comes
  /// back.
  private func confirmDelete(_ profile: BrowserProfile) {
    let actions = app.actions
    let target = actions.profileTakingOver(from: profile.id)
    let count = library.workspaces(onProfile: profile.id).filter { !$0.isPrivate }.count
    let moves = count == 0 ? "" : "Its \(count) \(count == 1 ? "workspace" : "workspaces") \(count == 1 ? "moves" : "move") to **\(target.name)**. "
    let applets = library.applets(in: .profile(profile.id)).isEmpty ? "" : "Its pinned pages go there too, as many as fit. "
    let id = profile.id
    let modals = env.modals
    let title = "Delete “\(profile.name)”?"
    let message = "\(moves)\(applets)You'll be signed out of every site you signed in to in this profile, and its cookies and site data are deleted. This can't be undone."
    // Over Settings, which stays on Profiles (it closed, and both buttons opened it again).
    if let sheets = TwinPreferences.sheets(for: env) {
      sheets.ask("deleteProfile", SensitiveOperation(title: title, message: message, icon: .symbol("person.crop.circle.badge.xmark"), buttons: [
        ModalButton(title: "Delete Profile", style: .mildDanger, shortcutEnabled: false) { actions.deleteProfile(id) },
        ModalButton(title: "Cancel", style: .cancelAction) {},
      ]))
      return
    }
    modals.present(.modalAlert(ModalContent(
      title: "Delete “\(profile.name)”?", icon: .symbol("person.crop.circle.badge.xmark"),
      text: "\(moves)\(applets)You'll be signed out of every site you signed in to in this profile, and its cookies and site data are deleted. This can't be undone.",
      buttons: [
        ModalButton(title: "Delete Profile", style: .mildDanger, shortcutEnabled: false) {
          actions.deleteProfile(id)
          modals.present(.accountPreferences(.profiles))
        },
        ModalButton(title: "Cancel", style: .cancelAction) { modals.present(.accountPreferences(.profiles)) },
      ]), large: false))
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    scroll.frame = bounds
    let width = bounds.width
    var y: CGFloat = 4
    intro.textColor = TwinSettings.secondaryText
    let ih = ceil(intro.sizeThatFits(NSSize(width: width - 28 + 4, height: .greatestFiniteMagnitude)).height)
    intro.frame = CGRect(x: 14 - 2, y: y, width: width - 28 + 4, height: ih)
    y += ih + 12
    // The columns' headers: "Profiles" and New Profile over the left, "Workspaces" (22 pt) over the right.
    let leftWidth: CGFloat = 390
    let rightX = leftWidth + 24
    let rightWidth = max(0, width - rightX)
    newProfile.color = NSColor.secondaryLabelColor.opacity(0.3)
    newProfile.hoveredColor = NSColor.secondaryLabelColor.opacity(0.2)
    let nl = newLabel.intrinsicContentSize
    let plus = TwinSymbols.image("plus", pointSize: 13, color: .labelColor, appearance: appearance, scale: scale)
    let ps = plus?.size ?? .zero
    let bw = 3 + 10 + ps.width + 4 + nl.width - 4 + 10 + 3
    let bh = max(nl.height, ps.height) + 4
    newProfile.frame = CGRect(x: leftWidth - bw, y: y, width: bw, height: bh)
    newIcon.contents = plus?.image
    newIcon.contentsScale = plus?.scale ?? scale
    newIcon.frame = CGRect(x: 13, y: (bh - ps.height) / 2, width: ps.width, height: ps.height)
    newLabel.textColor = .labelColor
    newLabel.frame = CGRect(x: 13 + ps.width + 4 - 2, y: (bh - nl.height) / 2, width: nl.width, height: nl.height)
    let headerHeight = max(bh, 22)
    profilesLabel.textColor = TwinSettings.secondaryText
    let pl = profilesLabel.intrinsicContentSize
    profilesLabel.frame = CGRect(x: 14 - 2, y: y + (bh - pl.height) / 2, width: pl.width, height: pl.height)
    newProfile.frame.origin.y = y
    workspacesLabel.textColor = TwinSettings.secondaryText
    let wl = workspacesLabel.intrinsicContentSize
    workspacesLabel.frame = CGRect(x: rightX + 14 - 2, y: y + (22 - wl.height) / 2, width: wl.width, height: wl.height)
    let leftCardY = y + bh + 8
    let rightCardY = y + 22 + 8
    profilesCard.frame = CGRect(x: 0, y: leftCardY, width: leftWidth, height: 180)
    workspacesCard.frame = CGRect(x: rightX, y: rightCardY, width: rightWidth, height: 180)
    y = max(leftCardY, rightCardY) + 180 + 12
    _ = headerHeight
    // What a profile keeps apart: two labelled lines, 4 pt apart.
    for (k, label) in noteLabels.enumerated() {
      let icon = TwinSymbols.image(notes[k].icon, pointSize: 11, color: TwinSettings.secondaryText, appearance: appearance, scale: scale)
      let iw = icon?.size.width ?? 0
      label.textColor = TwinSettings.secondaryText
      let textX = 14 + iw + 6
      let lh = ceil(label.sizeThatFits(NSSize(width: width - textX - 14 + 4, height: .greatestFiniteMagnitude)).height)
      label.frame = CGRect(x: textX - 2, y: y, width: width - textX - 14 + 4, height: lh)
      if let icon {
        noteIcons[k].contents = icon.image
        noteIcons[k].contentsScale = icon.scale
        let line = ceil(TwinSettings.subtitleFont.ascender - TwinSettings.subtitleFont.descender)
        noteIcons[k].frame = CGRect(x: 14, y: y + (line - icon.size.height) / 2, width: icon.size.width, height: icon.size.height)
      }
      y += lh + (k + 1 < noteLabels.count ? 4 : 0)
    }
    y += 16
    column.frame = CGRect(x: 0, y: 0, width: width, height: max(bounds.height, y))
  }
}

/// A Settings card that scrolls inside (`ScrollView { VStack } .frame(height:) .settingsCard()`): its rows with hairlines
/// between them, on the card's 4.5 % fill with its 8 % edge, r10.
@MainActor
final class TwinScrollingCard: NSView {
  private let scroll = NSScrollView()
  private let column = TwinSettingsPage.Flipped()
  private let edge = TwinStillShapeLayer()
  private var rows: [TwinListRow] = []
  private var hairlines: [CALayer] = []

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = column
    column.wantsLayer = true
    addSubview(scroll)
    edge.fillColor = nil
    edge.lineWidth = 1
    edge.zPosition = 10
    layer?.addSublayer(edge)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func setRows(_ new: [TwinListRow]) {
    for r in rows { r.removeFromSuperview() }
    for h in hairlines { h.removeFromSuperlayer() }
    rows = new
    hairlines = []
    for r in rows { column.addSubview(r) }
    for _ in rows.dropFirst() {
      let line = TwinStillLayer()
      column.layer?.addSublayer(line)
      hairlines.append(line)
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = NSColor.labelColor.opacity(0.045).cgColor(in: appearance)
    edge.frame = bounds
    edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 9.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    scroll.frame = bounds
    var y: CGFloat = 0
    for (k, row) in rows.enumerated() {
      if k > 0 {
        hairlines[k - 1].frame = CGRect(x: 14, y: y, width: bounds.width - 14, height: 1)
        hairlines[k - 1].backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
        y += 1
      }
      let h = row.height(width: bounds.width)
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
    column.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, y))
  }
}

/// A profile's row (see `TwinProfilesPage`): 14 pt in, 8 above and below.
@MainActor
final class TwinProfileRow: NSView, TwinListRow {
  /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
  /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
  private let app: AppState
  private let profile: BrowserProfile
  private let workspaces: [Workspace]
  private let isDefault: Bool
  private let menuItems: () -> [DewMenuItem]
  private let rename: () -> Void
  private let badge = TwinStillLayer()
  private let initial = TwinLabel(labelWithString: "")
  private let name = TwinLabel(labelWithString: "")
  private let chip = TwinLabel(labelWithString: "Default")
  private let chipFill = TwinStillLayer()
  /// The chip's accent, read while in a window (the page's observation doesn't read the palette; layout reads this).
  private let colorFeed = TwinPaletteFeed()
  private let summary = TwinLabel(labelWithString: "")
  private var icons: [CALayer] = []
  /// Each icon's 22 pt box, for its tooltip (`.dewToolTip(ws.displayTitle)`).
  private var iconHosts: [NSView] = []
  private var tips: [TwinToolTip] = []
  private let more = TwinBasicButton(symbol: "ellipsis.circle.fill", pointSize: 17, color: .secondaryLabelColor, weight: .semibold)
  private var field: NSTextField?
  /// The first four workspaces' icons and their loaded images (an image or site icon), read in `iconObservation`:
  /// layout draws these (port rule 1), and again once an image loads.
  private var shownIcons: [TwinShownWorkspaceIcon] = []
  private var iconObservation: TwinObservation?

  init(app: AppState, profile: BrowserProfile, workspaces: [Workspace], summary: String, isDefault: Bool, menu: @escaping () -> [DewMenuItem],
       rename: @escaping () -> Void) {
    self.app = app
    self.profile = profile
    self.workspaces = workspaces
    self.isDefault = isDefault
    self.menuItems = menu
    self.rename = rename
    super.init(frame: .zero)
    wantsLayer = true
    badge.cornerRadius = 13
    layer?.addSublayer(badge)
    initial.font = NSFont(descriptor: NSFont.systemFont(ofSize: 26 * 0.55, weight: .semibold).fontDescriptor.withDesign(.rounded)!, size: 26 * 0.55)
    initial.stringValue = profile.initial
    initial.alignment = .center
    addSubview(initial)
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.stringValue = profile.name
    name.lineBreakMode = .byTruncatingTail
    addSubview(name)
    chip.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .medium)
    chip.isHidden = !isDefault
    chipFill.isHidden = !isDefault
    layer?.addSublayer(chipFill)
    addSubview(chip)
    self.summary.font = .systemFont(ofSize: 10)
    self.summary.stringValue = summary
    self.summary.lineBreakMode = .byTruncatingTail
    addSubview(self.summary)
    for _ in workspaces.prefix(4) {
      let icon = TwinStillLayer()
      icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(icon)
      icons.append(icon)
    }
    for ws in workspaces.prefix(4) {
      let host = NSView()
      addSubview(host)
      iconHosts.append(host)
      let title = ws.displayTitle
      tips.append(TwinToolTip(on: host, app: app, text: { title }))
    }
    tips.append(TwinToolTip(on: chip, app: app, text: { "New workspaces start in this profile" }))
    more.action = { [weak self] in
      guard let self else { return }
      TwinMenus.menu(self.menuItems()).popUp(positioning: nil, at: CGPoint(x: 0, y: self.more.bounds.maxY + 2), in: self.more)
    }
    more.opensMenu { [weak self] in self?.menuItems() ?? [] }
    more.setAccessibilityLabel("\(profile.name) options")
    more.setAccessibilityIdentifier("preferences.profiles.menu.\(profile.name)")
    E2EViewFramesTwin.tag(more, "preferences.profiles.menu.\(profile.name)")
    addSubview(more)
    E2EViewFramesTwin.tag(self, "preferences.profiles.row.\(profile.name)")
    iconObservation = TwinObservation(value: { [weak self] in self?.readIcons() ?? [] }, changed: { [weak self] _ in
      guard let self else { return }
      self.shownIcons = self.readIcons()
      self.needsLayout = true
    })
    shownIcons = readIcons()
  }

  private func readIcons() -> [TwinShownWorkspaceIcon] { workspaces.prefix(4).map { TwinShownWorkspaceIcon($0) } }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    colorFeed.follow(self, app: app)
  }

  /// Renaming: the field in the name's place.
  func showField(_ field: NSTextField) {
    self.field = field
    name.isHidden = true
    chip.isHidden = true
    chipFill.isHidden = true
    addSubview(field)
  }

  func height(width: CGFloat) -> CGFloat {
    let text = ceil(name.intrinsicContentSize.height) + 2 + ceil(summary.intrinsicContentSize.height)
    return max(26, 22, text) + 16
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let color = TwinWorkspaceSettings.ProfileButton.color(profile.color)
    badge.backgroundColor = color.cgColor(in: appearance)
    badge.frame = CGRect(x: 14, y: (bounds.height - 26) / 2, width: 26, height: 26)
    initial.textColor = NSColor.white.readable(on: color)
    let iss = initial.intrinsicContentSize
    initial.frame = CGRect(x: badge.frame.midX - iss.width / 2, y: badge.frame.midY - iss.height / 2, width: iss.width, height: iss.height)
    // From the end: ⋯ (22 pt), then the icons (22 pt each, 4 pt over one another), 10 pt apart.
    var end = bounds.width - 14
    more.frame = CGRect(x: end - 22, y: (bounds.height - 22) / 2, width: 22, height: 22)
    end = more.frame.minX - 10
    if !icons.isEmpty {
      let n = CGFloat(icons.count)
      let iconsWidth = n * 22 - (n - 1) * 4
      var x = end - iconsWidth
      for (k, shown) in shownIcons.prefix(icons.count).enumerated() {
        if let drawn = TwinWorkspaceIcon.draw(shown.icon, glyph: shown.glyph, loaded: shown.loaded, color: nil, fontSize: 12, weight: .regular, box: 18,
                                              imageCornerRadius: 4, maxGlyphWidth: nil, appearance: appearance, scale: scale) {
          icons[k].contents = drawn.image
          icons[k].contentsScale = scale
          icons[k].frame = drawn.frame.offsetBy(dx: x + 2, dy: (bounds.height - 18) / 2)
        }
        iconHosts[k].frame = CGRect(x: x, y: (bounds.height - 22) / 2, width: 22, height: 22)
        x += 22 - 4
      }
      end -= iconsWidth + 10
    }
    let lead = badge.frame.maxX + 10
    let ns = name.intrinsicContentSize
    let ss = summary.intrinsicContentSize
    let top = (bounds.height - ns.height - 2 - ss.height) / 2
    let textWidth = max(0, end - lead)
    let chipWidth: CGFloat = isDefault ? chip.intrinsicContentSize.width - 4 + 12 + 6 : 0
    name.textColor = .labelColor
    name.frame = CGRect(x: lead - 2, y: top, width: min(ns.width, max(0, textWidth - chipWidth + 4)), height: ns.height)
    if isDefault, !chip.isHidden {
      let cs = chip.intrinsicContentSize
      let fill = CGRect(x: name.frame.maxX - 2 + 6, y: top + (ns.height - cs.height - 2) / 2, width: cs.width - 4 + 12, height: cs.height + 2)
      chipFill.frame = fill
      chipFill.cornerRadius = fill.height / 2
      chipFill.backgroundColor = colorFeed.colors.accent.opacity(0.15).cgColor(in: appearance)
      chip.textColor = colorFeed.colors.accent
      chip.frame = CGRect(x: fill.minX + 6 - 2, y: fill.minY + 1, width: cs.width, height: cs.height)
    }
    if let field {
      let fh = field.intrinsicContentSize.height
      field.frame = CGRect(x: lead - 2, y: top + (ns.height - fh) / 2, width: textWidth + 4, height: fh)
    }
    summary.textColor = .secondaryLabelColor
    summary.frame = CGRect(x: lead - 2, y: top + ns.height + 2, width: min(ss.width, textWidth + 4), height: ss.height)
  }

  // Pointer action: profile-double-click
  override func mouseDown(with event: NSEvent) {
    // Pointer action: profile-double-click
    guard event.clickCount == 2, field == nil, name.frame.insetBy(dx: -2, dy: -2).contains(convert(event.locationInWindow, from: nil)) else { return }
    rename()
  }
}

/// A workspace and its profile (`workspaceRow`): its icon (13 pt in 18, r4) in 20 pt, its name, and the profile's menu
/// (`ProfilePickerMenu`) at the end; 14 pt in, 6 above and below.
@MainActor
final class TwinProfileWorkspaceRow: NSView, TwinListRow {
  private let app: AppState
  private let workspace: Workspace
  private let icon = TwinStillLayer()
  private let title = TwinLabel(labelWithString: "")
  private let picker = TwinWorkspaceSettings.ProfileButton()
  /// The workspace's profile when the row was made (the page makes its rows again when it changes): layout shows this.
  private let profile: BrowserProfile
  /// The workspace's icon and its loaded image, read in `iconObservation`: layout draws these (port rule 1).
  private var shownIcon: TwinShownWorkspaceIcon
  private var iconObservation: TwinObservation?

  init(app: AppState, workspace: Workspace) {
    self.app = app
    self.workspace = workspace
    profile = app.library.profile(of: workspace)
    shownIcon = TwinShownWorkspaceIcon(workspace)
    super.init(frame: .zero)
    wantsLayer = true
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    title.font = .systemFont(ofSize: 13)
    title.stringValue = workspace.displayTitle
    title.lineBreakMode = .byTruncatingTail
    addSubview(title)
    picker.action = { [weak self] in self?.openMenu() }
    picker.opensMenu { [weak self] in self?.menuItems ?? [] }
    picker.setAccessibilityIdentifier("profilePicker.\(workspace.id.uuidString)")
    E2EViewFramesTwin.tag(picker, "profilePicker.\(workspace.id.uuidString)")
    addSubview(picker)
    E2EViewFramesTwin.tag(self, "preferences.profiles.workspace.\(workspace.displayTitle)")
    iconObservation = TwinObservation(value: { [weak workspace] in workspace.map { TwinShownWorkspaceIcon($0) } }, changed: { [weak self] _ in
      guard let self else { return }
      self.shownIcon = TwinShownWorkspaceIcon(self.workspace)
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { max(20, picker.fittingSize.height, ceil(title.intrinsicContentSize.height)) + 12 }

  private func openMenu() {
    TwinMenus.menu(menuItems).popUp(positioning: nil, at: CGPoint(x: 0, y: picker.bounds.maxY + 2), in: picker)
  }

  private var menuItems: [DewMenuItem] {
    let current = app.library.profile(of: workspace)
    var items: [DewMenuItem] = app.library.profiles.map { profile in
      .button(profile.name, checked: profile.id == current.id) { [weak self] in
        guard let self else { return }
        self.app.actions.setProfile(profile.id, for: self.workspace)
      }
    }
    items += [.divider, .button("New Profile") { [weak self] in
      guard let self else { return }
      self.app.actions.createProfile(for: self.workspace)
    }]
    return items
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    if let drawn = TwinWorkspaceIcon.draw(shownIcon.icon, glyph: shownIcon.glyph, loaded: shownIcon.loaded, color: nil, fontSize: 13, weight: .regular, box: 18,
                                          imageCornerRadius: 4, maxGlyphWidth: nil, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: 14 + 1, dy: (bounds.height - 18) / 2)
    }
    picker.show(profile, appearance: appearance, scale: scale)
    let ps = picker.fittingSize
    picker.frame = CGRect(x: bounds.width - 14 - ps.width, y: (bounds.height - ps.height) / 2, width: ps.width, height: ps.height)
    title.textColor = .labelColor
    let ts = title.intrinsicContentSize
    let x: CGFloat = 14 + 20 + 8
    title.frame = CGRect(x: x - 2, y: (bounds.height - ts.height) / 2, width: min(ts.width, max(0, picker.frame.minX - 8 - x + 4)), height: ts.height)
  }
}

/// A workspace's icon as a row draws it: the icon and, for an image or site icon, its image once loaded
/// (`TwinWorkspaceIcon.loadedImage`), read together in the row's observation (`TwinWorkspaceIcon.draw(_:loaded:…)`).
struct TwinShownWorkspaceIcon: Equatable {
  let icon: WorkspaceIcon
  /// Dew's own workspaces' tile glyph, drawn in the icon's place (`SpecialWorkspaceGlyph`).
  let glyph: SpecialWorkspaceGlyph?
  let loaded: NSImage?

  @MainActor init(_ workspace: Workspace) {
    icon = workspace.workspaceIcon
    glyph = SpecialWorkspaceGlyph.glyph(for: workspace)
    loaded = TwinWorkspaceIcon.loadedImage(icon)
  }
}
