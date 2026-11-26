import AppKit
import DewCore

/// The workspace settings' popover (Rows/WorkspaceViews.swift's `WorkspaceSettingsPopover`, in AppKit), beside the
/// workspace's title (its arrow at the pill), 310 pt, 15 pt in, on the theme's background at the frame's glass fill: the
/// icon (a 35 pt button, the primary at 8 % hovered or while its picker is open), the name field (title 3 medium, on the
/// background a step lighter, r10) with Save / Cancel / Surprise me / Delete once there's something to do; then
/// "Preferences": the profile (a menu of the profiles, New Profile…, Manage Profiles…) and Incognito. Return saves (or
/// runs the button), Esc reverts and closes (deleting a workspace that was never named); closing it keeps a typed name.
///
/// The icon button opens the emoji and icon picker over the settings (`TwinIconPicker`), the popover growing for it at
/// once while the two cross-fade (0.15 s ease).
///
/// Not built yet: the extensions' settings (`TwinStub`).
@MainActor
final class TwinWorkspaceSettings: NSView, NSTextFieldDelegate {
  private let app: AppState
  let workspace: Workspace
  private let iconButton = FocusableButton()
  private let iconLayer = TwinStillLayer()
  private let nameBox = TwinStillLayer()
  private let field: SidebarNSTextField
  private let action = TwinRenameButton()
  private let preferences = TwinLabel(labelWithString: "Preferences")
  private let profileLabel = TwinLabel(labelWithString: "Profile")
  private let profileHelp = HelpIcon()
  private let profileButton = ProfileButton()
  private let incognitoLabel = TwinLabel(labelWithString: "Incognito")
  private let incognitoHelp = HelpIcon()
  private let incognito = NSSwitch()
  /// The switch at 80 %, as SwiftUI's `scaleEffect(0.8, anchor: .trailing)` draws it: laid out at its full size, drawn
  /// smaller toward its trailing edge (an NSSwitch draws its own size whatever its frame).
  private let incognitoBox = NSView()
  private var tips: [TwinToolTip] = []
  /// The icon picker, laid over the settings while it's open.
  private var picker: TwinIconPicker?
  /// The name being typed, kept on the workspace too (`WorkspaceLiveState.typedTitle`): a click outside reads it
  /// (`closedByClickOutside`). Layout reads this stored copy, never the observable one.
  private var newTitle: String { didSet { workspace.liveState.typedTitle = newTitle } }
  private var observation: TwinObservation?
  /// Told after the settings took a change of what they show (their `fittingSize` may have changed with it): the presenter
  /// sizes the popover to it, as SwiftUI's popover follows its content. The title's own observation asks the presenter
  /// too, but it can run before this one has taken the change (both see the same write, in no set order): the popover
  /// then kept the settings' size under the icon picker, and the 🚀 cell sat below it (6 of 7 runs).
  var fittingSizeChanged: (() -> Void)?
  static let width: CGFloat = 310

  /// What the settings show (WorkspaceSettingsPopover's inputs), read in its observation: `layout()` and the size read
  /// only this.
  private struct Shown: Equatable {
    var isPrivate = false
    /// The tour's Playground: never incognito, and stays on Personal (`BrowserActions.editWorkspace`).
    var playground = false
    var icon: WorkspaceIcon?
    var title: String?
    /// The icon's picture once it has loaded (a site icon, an image).
    var loaded: NSImage?
    var editing: WorkspaceLiveState.EditingAttribute?
    var profile: BrowserProfile?
    var hasPages = false
    var accent = NSColor.clear
    var background = NSColor.clear
    /// The name being typed (`WorkspaceLiveState.typedTitle`): today's field is bound to it, so a write from elsewhere
    /// shows in the field.
    var typedTitle = ""

    init() {}

    @MainActor init(_ view: TwinWorkspaceSettings) {
      let workspace = view.workspace, app = view.app
      isPrivate = workspace.isPrivate
      playground = workspace.isPlayground
      icon = workspace.workspaceIcon
      loaded = TwinWorkspaceIcon.loadedImage(workspace.workspaceIcon)
      title = workspace.title
      editing = workspace.liveState.editingAttribute
      profile = app.library.profile(of: workspace)
      hasPages = !workspace.tabs.isEmpty
      accent = app.palette.accent
      background = app.palette.background
      typedTitle = workspace.liveState.typedTitle
    }
  }

  private var shown = Shown()
  /// The icon as last drawn, and what from: drawn again only when one of them changed.
  private var drawnIcon: (key: IconKey, drawn: TwinWorkspaceIcon.Drawn)?
  private struct IconKey: Equatable {
    var icon: WorkspaceIcon
    var loaded: NSImage?
    var appearance: NSAppearance.Name
    var scale: CGFloat
  }

  init(app: AppState, workspace: Workspace) {
    self.app = app
    self.workspace = workspace
    newTitle = workspace.title ?? ""
    // Today's `.onAppear { newTitle = workspace.title ?? "" }` (didSet doesn't run in init; the parameter, as self can't be
    // read before super.init).
    workspace.liveState.typedTitle = workspace.title ?? ""
    let titleSize = NSFont.preferredFont(forTextStyle: .title3).pointSize
    field = SidebarNSTextField(fieldFont: .systemFont(ofSize: titleSize, weight: .medium), autoFocus: workspace.liveState.editingAttribute == .title,
                               accent: app.palette.accent)
    super.init(frame: .zero)
    wantsLayer = true
    iconButton.radius = 10
    // Today's `.standard(color:hoveredColor: .primary.opacity(0.08), pressedColor: .primary.opacity(0.05), …)`.
    iconButton.hoveredColor = NSColor.labelColor.opacity(0.08)
    iconButton.pressedColor = NSColor.labelColor.opacity(0.05)
    iconButton.scaleAmount = 0.97
    iconButton.content.layer?.addSublayer(iconLayer)
    iconButton.action = { [weak self] in
      guard let self else { return }
      let editing = self.workspace.liveState.editingAttribute
      self.workspace.liveState.editingAttribute = editing == .icon ? .settings : .icon
    }
    iconButton.setAccessibilityIdentifier("workspaceTitle.icon")
    iconButton.setAccessibilityLabel("Change icon")
    E2EViewFramesTwin.tag(iconButton, "workspaceSettings.icon")
    addSubview(iconButton)
    nameBox.cornerRadius = 10
    nameBox.cornerCurve = .continuous
    layer?.addSublayer(nameBox)
    // Today's `focusOnDemand` (without autoFocus): focus only from a click in the field or Tab, not because the popover
    // opening picked its first field (that selected the name on every open).
    field.focusOnDemand = workspace.liveState.editingAttribute != .title
    field.drawsBackground = false
    field.isBezeled = false
    field.isBordered = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.placeholderString = "Enter title"
    // Today's `SidebarTextField(…, kerning: 0.1)`: the name as kerned text the field keeps while typing.
    field.allowsEditingTextAttributes = true
    setField(newTitle)
    field.delegate = self
    TwinAccessibility.setIdentifier("workspaceTitle.rename", on: field)
    E2EViewFramesTwin.tag(field, "workspaceSettings.name")
    addSubview(field)
    action.action = { [weak self] in self?.mainAction() }
    addSubview(action)
    preferences.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
    preferences.textColor = .secondaryLabelColor
    for label in [profileLabel, incognitoLabel] { label.font = .systemFont(ofSize: 13, weight: .medium) }
    incognitoBox.wantsLayer = true
    incognitoBox.addSubview(incognito)
    for view in [preferences, profileLabel, profileHelp, profileButton, incognitoLabel, incognitoHelp, incognitoBox] as [NSView] { addSubview(view) }
    profileButton.action = { [weak self] in self?.openProfiles() }
    profileButton.opensMenu { [weak self] in self?.profileItems ?? [] }
    E2EViewFramesTwin.tag(profileButton, "profilePicker.\(workspace.id.uuidString)")
    profileButton.setAccessibilityIdentifier("profilePicker.\(workspace.id.uuidString)")
    E2EViewFramesTwin.tag(profileLabel, "workspaceSettings.profile")
    incognito.target = self
    incognito.action = #selector(toggleIncognito)
    tips = [
      TwinToolTip(on: iconButton, app: app) { [DewToolTip("Change icon")] },  // rows: no VoiceOver help, as today
      TwinToolTip(on: profileHelp, app: app, text: { [weak workspace] in
        workspace?.isPrivate == true ? WorkspaceProfileTexts.profileWhileIncognitoHint : WorkspaceProfileTexts.profileHint
      }, kind: .info),
      TwinToolTip(on: incognitoHelp, app: app, text: { WorkspaceProfileTexts.incognitoHint }, kind: .info),
    ]
    shown = Shown(self)
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0) } ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Shown(self)
      // Today's `Bindable(workspace.liveState).typedTitle`: a name written elsewhere shows in the field.
      if self.shown.typedTitle != self.newTitle {
        self.newTitle = self.shown.typedTitle
        self.setField(self.newTitle)
      }
      self.update()
      self.fittingSizeChanged?()
    })
    update()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The icon button as today's SwiftUI Button is with keyboard navigation on: a key view, the system's focus ring round
  /// its bounds as a plain rectangle (the style's 10 pt radius rounds only its background; 20 Nov: today's
  /// ring has square corners, the twin's rounded ones were ~60 px off a capture), Space presses it. SwiftUI focuses a popover's first focusable as it opens, so it has the ring then
  /// (19 Nov: with keyboard navigation on, today's Workspace Settings showed the ring round
  /// the icon in every capture).
  final class FocusableButton: TwinStandardButton {
    override var acceptsFirstResponder: Bool { FullKeyboardAccess.shared.isOn && isEnabled }
    override var canBecomeKeyView: Bool { FullKeyboardAccess.shared.isOn && isEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(rect: bounds).fill() }
    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.intersection([.command, .option, .control]).isEmpty, event.charactersIgnoringModifiers == " " {
        action?()
        return
      }
      super.keyDown(with: event)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // As it opens, the first key view takes the focus (today's popover focuses the icon button), unless the name is
    // being typed (`editing == .title` gives the field the keyboard).
    guard window != nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, FullKeyboardAccess.shared.isOn, self.editing != .title,
            window.firstResponder === window || window.firstResponder == nil else { return }
      window.makeFirstResponder(self.iconButton)
    }
  }

  private var editing: WorkspaceLiveState.EditingAttribute? { shown.editing }
  private var showCancel: Bool { newTitle.trimmingCharacters(in: .whitespaces).isEmpty }
  private var showSurpriseMe: Bool { showCancel && shown.title?.trimmingCharacters(in: .whitespaces).isEmpty != false }
  private var showDelete: Bool { showCancel && !showSurpriseMe && !shown.hasPages }
  private var showsAction: Bool { newTitle != (shown.title ?? "") || showSurpriseMe }

  /// The workspace's extensions after Incognito (group 3's section; `ExtensionsSettingsSlot`), 12 pt below it.
  private lazy var extensionsSection: TwinPinnedExtensionsSection? = Group3Shell.settingsSection(app: app, workspace: workspace).map { section in
    addSubview(section)
    return section
  }
  private var extensionsHeight: CGFloat {
    guard let extensionsSection else { return 0 }
    let h = extensionsSection.height(width: Self.width - 30)
    return h > 0 ? 12 + h : 0
  }

  /// SwiftUI's VStack (spacing 12): "Preferences" at its text's height, each row as tall as its tallest part (the label,
  /// the 16 pt "?", the menu or the switch at its full size).
  private var preferencesHeight: CGFloat { ceil(preferences.intrinsicContentSize.height) }
  private var profileRowHeight: CGFloat { max(ceil(profileLabel.intrinsicContentSize.height), 16, ceil(profileButton.fittingSize.height)) }
  private var incognitoRowHeight: CGFloat { max(ceil(incognitoLabel.intrinsicContentSize.height), 16, ceil(incognito.intrinsicContentSize.height)) }
  private var settingsHeight: CGFloat { preferencesHeight + 12 + profileRowHeight + 12 + incognitoRowHeight + extensionsHeight }

  override var fittingSize: NSSize {
    let iconPicker = editing == .icon
    return NSSize(width: Self.width, height: 15 + Metrics.workspaceTitleHeight + 12 + (iconPicker ? max(settingsHeight, 220) : settingsHeight) + 15)
  }

  /// The settings ↔ icon picker swap's curve: `.animationWrapper(.easeInOut(duration: 0.15), value: showsIconPicker)`, once
  /// the popover is on screen (it opens with the picker already shown at once).
  private var swapMotion: Animation? { window == nil ? nil : AnimationPolicy.app(.easeInOut(duration: 0.15)) }
  /// Whether the picker was over the settings at the last layout (their fade runs when it changes).
  private var laidOutPicker: Bool?

  /// A view's alpha to `alpha`: the model at once, and on `motion` an additive fade of its layer from where it was
  /// (`alphaValue` stays the view's truth for the dimmed rows and the disabled profile button).
  private static func fade(_ view: NSView, to alpha: CGFloat, motion: Animation?) {
    let old = view.alphaValue
    guard old != alpha else { return }
    view.alphaValue = alpha
    guard let motion, let layer = view.layer, let fade = motion.caAnimation(keyPath: "opacity", in: layer) as? CABasicAnimation else { return }
    fade.fromValue = Float(old - alpha)
    fade.toValue = Float(0)
    fade.isAdditive = true
    TwinLayerMotion.startsShown(fade)
    layer.add(fade, forKey: "twin.swap.opacity")
  }

  private func update() {
    if editing == .icon, picker == nil {
      let view = TwinIconPicker(app: app, sections: true, hasDefault: false, width: Self.width - 30, selected: { [weak workspace] in workspace?.icon },
                                onPick: { [weak self] icon in
                                  guard let self, let icon else { return }
                                  self.app.actions.editWorkspace(self.workspace, icon: icon, iconURL: .some(nil))
                                })
      let ws = workspace
      view.customImage = { [weak app] url in app?.storeWorkspaceIcon(from: url, for: ws) }
      view.customLink = { [weak app] url in
        let isImage = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico"].contains(url.pathExtension.lowercased())
        app?.actions.editWorkspace(ws, iconURL: .some(isImage ? url : FaviconLoader.faviconURL(forSite: url)))
      }
      addSubview(view)
      picker = view
      // The overlay's default insertion (`.opacity`) on the swap's 0.15 s ease; at once as the popover first shows with it.
      if let motion = swapMotion, let layer = view.layer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
      }
    } else if editing != .icon, let view = picker {
      picker = nil
      // Its removal (`.opacity`): it fades where it was, taking no clicks and gone to accessibility, then goes.
      if let motion = swapMotion, let layer = view.layer {
        view.leaving = true
        TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak view] in view?.removeFromSuperview() }
      } else {
        view.removeFromSuperview()
      }
    }
    _ = extensionsSection
    incognito.state = shown.isPrivate ? .on : .off
    TwinAccent.apply(shown.accent, to: incognito)  // `.tint(palette.accent)`
    // The profile's button (its badge, name and ⇕), set here, not in layout.
    if let profile = shown.profile {
      profileButton.show(profile, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
    }
    profileButton.isEnabledButton = !shown.isPrivate && !shown.playground
    incognito.isEnabled = !shown.playground
    field.focusOnDemand = editing != .title
    if editing == .title, window?.firstResponder !== field.currentEditor() { window?.makeFirstResponder(field) }
    needsLayout = true
  }

  @objc private func toggleIncognito() {
    app.actions.editWorkspace(workspace, isPrivate: incognito.state == .on, userInitiated: false)
  }

  private func openProfiles() {
    TwinMenus.menu(profileItems).popUp(positioning: nil, at: CGPoint(x: 0, y: profileButton.bounds.maxY + 2), in: profileButton)
  }

  private var profileItems: [DewMenuItem] {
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
    }, .button("Manage Profiles") { [weak self] in
      guard let self else { return }
      self.workspace.liveState.editingAttribute = nil
      self.app.commandSystem?.env.modals.present(.accountPreferences(.profiles))
    }]
    return items
  }

  /// The field's text as today's `SidebarTextField.apply` sets it: kerned 0.1, in its font, in the label colour.
  private func setField(_ value: String) {
    let font = field.font ?? .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .medium)
    field.attributedStringValue = NSAttributedString(string: value, attributes: [.kern: 0.1, .font: font, .foregroundColor: NSColor.labelColor])
  }

  func controlTextDidBeginEditing(_ notification: Notification) { field.configureEditor() }
  func controlTextDidChange(_ notification: Notification) {
    newTitle = field.stringValue
    needsLayout = true
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      mainAction()
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      exitAction()
      return true
    default:
      return false
    }
  }

  private func mainAction() {
    if showDelete {
      workspace.liveState.editingAttribute = nil
      app.actions.deleteWorkspace(workspace)
      return
    }
    var icon: String?
    if showSurpriseMe {
      let pick = RandomWorkspaceNames.all.randomElement() ?? ("…", "circle.fill")
      newTitle = pick.title
      setField(newTitle)
      icon = pick.icon
    } else if showCancel {
      newTitle = workspace.title ?? ""
      setField(newTitle)
      needsLayout = true
      return
    }
    app.actions.editWorkspace(workspace, title: newTitle, icon: icon ?? workspace.icon ?? "")
    workspace.liveState.editingAttribute = nil
  }

  /// Esc: an unnamed workspace is cancelled only while nothing is in it but a fresh New Page (`BrowserActions.cancelNaming`):
  /// one holding pages (a new window's, named later) kept them.
  private func exitAction() {
    newTitle = workspace.title ?? ""
    app.actions.cancelNaming(workspace)
  }

  /// A click outside the settings cancels the workspace: they're still open since it was created to be named, and nothing
  /// was put in it (never named, no name typed, icon, Incognito and profile as created, nothing in it but a fresh New
  /// Page). An unnamed workspace's settings opened later never do. Beyond Esc's rule (`exitAction`): a click can land
  /// anywhere, so it never deletes a workspace in use. (`WorkspaceSettingsPopover.cancelsOnClickOutside`.)
  static func cancelsOnClickOutside(_ workspace: Workspace) -> Bool {
    let live = workspace.liveState
    guard live.editingAttribute != nil, let created = live.untouchedSinceCreated else { return false }
    return created == .init(workspace) && workspace.title?.isEmpty != false
      && live.typedTitle.trimmingCharacters(in: .whitespaces).isEmpty && workspace.onlyContainsFreshNewPage
  }

  /// The popover closed for a click outside it: a new workspace nothing was put in (`cancelsOnClickOutside`) is cancelled
  /// as Esc cancels it, deleted, and the previous workspace comes back; the click does nothing else
  /// (`NewWorkspaceClickCancel`). Anything else just closes; a typed name is kept by `popoverClosed`. Called for a press
  /// in its browser window before AppKit's close (`NewWorkspaceClickCancel`), else by that close
  /// (`TwinWorkspaceSettingsPresenter.popoverWillClose`). True: cancelled. (`WorkspaceSettingsPopover.closedByClickOutside`.)
  @discardableResult
  static func closedByClickOutside(_ workspace: Workspace, app: AppState) -> Bool {
    let cancels = cancelsOnClickOutside(workspace)
    // A typed name is kept, here first (`popoverClosed` keeps it too): settings closed by their attribute can go without
    // that. Kept, it's the new workspace's first name, and Lazy Search opens in it (`onNamedAfterCreating`).
    let typed = workspace.liveState.typedTitle.trimmingCharacters(in: .whitespaces)
    if !cancels, !typed.isEmpty, typed != workspace.title {
      app.actions.editWorkspace(workspace, title: typed, icon: workspace.icon ?? "")
    }
    workspace.liveState.editingAttribute = nil
    guard cancels else { return false }
    app.actions.deleteWorkspace(workspace, undoable: false)
    return true
  }

  /// Closing the popover keeps a typed name (Esc reverts it first).
  /// A workspace the close cancelled (Esc or a click outside, never named) is gone by now, and its settings go with it:
  /// the name field's tag goes as the close starts, not when the popover's fade ends (each showing builds a new view, so
  /// nothing reuses this one). Any other close keeps it through the fade, as today's content stays in its popover until
  /// it's out, with the keyboard: the settings counted as gone while their window still had the keyboard, and a click on
  /// the title right after Esc only took the keyboard back to the browser window, so they didn't open again.
  /// `replaced`: the title taking over shows them again at once (`anchorWillLeave`), where today's one popover stays, so
  /// these go now too.
  func popoverClosed(replaced: Bool = false) {
    if replaced || app.library.workspace(withID: workspace.id) == nil { E2EViewFramesTwin.untag(field) }
    let title = newTitle.trimmingCharacters(in: .whitespaces)
    if !title.isEmpty, title != workspace.title { app.actions.editWorkspace(workspace, title: title, icon: workspace.icon ?? "") }
  }

  /// Whether the icon button's fill was the picker's at the last layout (nil before the first: the popover opens with it
  /// as it is).
  private var iconFillForPicker: Bool?

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let h = Metrics.workspaceTitleHeight
    var y: CGFloat = 15
    // The icon button and the name. The button's colour (`.primary` at 8 % while the picker shows) is under the popover's
    // `.animationWrapper(.easeInOut(duration: 0.15), value: showsIconPicker)`: its fill eases with the swap.
    let fillForPicker = editing == .icon
    let fillMotion = iconFillForPicker != nil && iconFillForPicker != fillForPicker ? AnimationPolicy.app(.easeInOut(duration: 0.15)) : nil
    iconFillForPicker = fillForPicker
    iconButton.setColor(NSColor.labelColor.opacity(fillForPicker ? 0.08 : 0), animation: fillMotion)
    iconButton.frame = CGRect(x: 15, y: y, width: h, height: h)
    if let icon = shown.icon {
      let key = IconKey(icon: icon, loaded: shown.loaded, appearance: appearance.name, scale: scale)
      if drawnIcon?.key != key,
         let drawn = TwinWorkspaceIcon.draw(icon, loaded: shown.loaded, color: nil, fontSize: 20, weight: .regular, box: h - 10, imageCornerRadius: 5,
                                            maxGlyphWidth: h - 2, appearance: appearance, scale: scale) {
        drawnIcon = (key, drawn)
        drawn.apply(to: iconLayer)
        iconLayer.contentsScale = scale
      }
      if let drawn = drawnIcon?.drawn { iconLayer.frame = drawn.frame.offsetBy(dx: 5, dy: 5) }
    }
    let box = CGRect(x: iconButton.frame.maxX + 8, y: y, width: Self.width - 15 - iconButton.frame.maxX - 8, height: h)
    nameBox.frame = box
    nameBox.backgroundColor = shown.background.highlighted(.low).cgColor(in: appearance)
    action.isHidden = !showsAction
    var end = box.maxX - 5
    if showsAction {
      action.show(surprise: showSurpriseMe, delete: showDelete, cancel: showCancel, accent: shown.accent, appearance: appearance)
      let s = action.fittingSize
      end -= s.width
      action.frame = CGRect(x: end, y: box.midY - s.height / 2, width: s.width, height: s.height)
      end -= 5
    }
    let fh = field.intrinsicContentSize.height
    field.frame = CGRect(x: box.minX + 10 - 2, y: box.midY - fh / 2, width: max(0, end - box.minX - 10 + 2), height: fh)
    y += h + 12
    // The settings (hidden under the icon picker).
    let showsPicker = editing == .icon
    // `.opacity(showsIconPicker ? 0 : 1)` outside the section's `.transaction { $0.animation = nil }`: the settings fade on
    // the swap's ease while the picker fades over them (the height snaps: `fittingSize` changes at once).
    let fadeMotion = laidOutPicker != nil && laidOutPicker != showsPicker ? swapMotion : nil
    laidOutPicker = showsPicker
    for view in ([preferences, profileHelp, incognitoHelp, incognitoBox] as [NSView]) + [extensionsSection].compactMap({ $0 }) {
      Self.fade(view, to: showsPicker ? 0 : 1, motion: fadeMotion)
    }
    // The profile's button: under the picker 0, else its own (50 % while Incognito is on, `isEnabledButton`).
    Self.fade(profileButton, to: showsPicker ? 0 : (profileButton.isEnabledButton ? 1 : 0.5), motion: fadeMotion)
    // Today's editor is as wide as its ScrollView (280 pt and a legacy scroll bar), centred over the 280 pt section.
    let scroller = TwinIconPicker.legacyScrollerWidth
    picker?.frame = CGRect(x: 15 - 12 - scroller / 2, y: y - 12, width: Self.width - 30 + 24 + scroller, height: max(settingsHeight, 220) + 12)
    let ps = preferences.intrinsicContentSize
    preferences.frame = CGRect(x: 15 - 2, y: y, width: ps.width, height: ps.height)
    y += preferencesHeight + 12
    func row(_ label: NSTextField, _ help: HelpIcon, dimmed: Bool, _ trailing: NSView, _ size: CGSize, height: CGFloat) {
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: 15 - 2, y: y + (height - ls.height) / 2, width: ls.width, height: ls.height)
      Self.fade(label, to: showsPicker ? 0 : (dimmed ? 0.5 : 1), motion: fadeMotion)
      // 8 pt after the label's words at their own width (the label's frame is that rounded up), the origin on a pixel as
      // SwiftUI's HStack places it (19 Nov: the "?" sat 0.74 px right and half a pixel high).
      let words = label.attributedStringValue.length > 0 ? label.attributedStringValue.size().width
        : (label.stringValue as NSString).size(withAttributes: [.font: label.font as Any]).width
      help.frame = TwinPixel.origin(CGRect(x: 15 + words + 8, y: y + (height - 16) / 2, width: 16, height: 16), scale: window?.backingScaleFactor ?? 2)
      trailing.frame = CGRect(x: Self.width - 15 - size.width, y: y + (height - size.height) / 2, width: size.width, height: size.height)
      y += height + 12
    }
    profileLabel.textColor = .labelColor
    row(profileLabel, profileHelp, dimmed: shown.isPrivate, profileButton, profileButton.fittingSize, height: profileRowHeight)
    incognitoLabel.textColor = (shown.isPrivate ? NSColor.labelColor : .secondaryLabelColor).opacity(shown.playground ? 0.5 : 1)
    let ss = incognito.intrinsicContentSize
    row(incognitoLabel, incognitoHelp, dimmed: false, incognitoBox, ss, height: incognitoRowHeight)
    incognito.frame = CGRect(origin: .zero, size: ss)
    // 80 % about the trailing edge's middle. The sublayer transform turns about the layer's anchor point `a`: a point p
    // draws at a + 0.8 (p − a) + t, and it should draw at (0.2 w, 0.1 h) + 0.8 p, so t = (0.2 w, 0.1 h) − 0.2 a.
    if let box = incognitoBox.layer {
      let a = CGPoint(x: box.anchorPoint.x * ss.width, y: box.anchorPoint.y * ss.height)
      box.sublayerTransform = CATransform3DConcat(CATransform3DMakeScale(0.8, 0.8, 1),
                                                  CATransform3DMakeTranslation(0.2 * ss.width - 0.2 * a.x, 0.1 * ss.height - 0.2 * a.y, 0))
    }
    incognito.contentFilters = []
    if let extensionsSection {
      let h = extensionsSection.height(width: Self.width - 30)
      extensionsSection.frame = CGRect(x: 15, y: y, width: Self.width - 30, height: h)
    }
  }

  /// "?" (secondary at 50 %) whose tooltip says what the row does.
  final class HelpIcon: NSView {
    private let glyph = TwinStillLayer()
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.addSublayer(glyph)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      if let image = TwinSymbols.image("questionmark.circle.fill", pointSize: 13, color: NSColor.secondaryLabelColor.opacity(0.5),
                                       appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: glyph)
        glyph.frame = TwinPixel.centred(image.size, on: CGPoint(x: bounds.midX, y: bounds.midY), scale: window?.backingScaleFactor ?? 2)
      }
    }
  }

  /// The profile's menu button (`ProfilePickerMenu`): its badge (16 pt: the initial on its colour), its name and ⇕ (9 pt
  /// semibold, secondary), 7 × 3 pt in.
  final class ProfileButton: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var action: (() -> Void)?
    // Its 50 % comes from the settings' layout (a fade with the rest as the icon picker closes).
    var isEnabledButton = true { didSet { if isEnabledButton != oldValue { TwinPointer.refresh(self); superview?.needsLayout = true } } }
    private let badge = TwinStillLayer()
    private let initial = TwinLabel(labelWithString: "")
    private let name = TwinLabel(labelWithString: "")
    private let chevron = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      badge.cornerRadius = 8
      layer?.addSublayer(badge)
      initial.font = NSFont(descriptor: NSFont.systemFont(ofSize: 16 * 0.55, weight: .semibold).fontDescriptor.withDesign(.rounded)!, size: 16 * 0.55)
      initial.alignment = .center
      addSubview(initial)
      name.font = .systemFont(ofSize: 13)
      addSubview(name)
      layer?.addSublayer(chevron)
      setAccessibilityRole(.popUpButton)
      setAccessibilityElement(true)
      TwinPointer.button(self) { [weak self] in self?.isEnabledButton ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Today's `HStack(spacing: 5) { badge 16; Text; ⇕ }.padding(.horizontal, 7)`: a `Text` is as wide as its words rounded up
    /// to a whole point, the symbol as wide as its image (9 pt for the 9 pt semibold ⇕). The twin had the label's frame − 4
    /// and 8 for the ⇕: 5 pt narrower, so the trailing button sat 2 px right of today's (20 Nov; measured on
    /// a Mac: SwiftUI's label 102 pt for "Personal").
    ///
    /// Rounded up to a device pixel, not a whole point: SwiftUI puts a `Text`'s frame on the pixel grid, so at 2x
    /// "Personal" is half a point narrower than the whole point the twin took, and the badge and name sat 1-1.5 px left of
    /// today's (macOS 27 at 2x: badge centre 437.4 px vs 438.9). At 1x a pixel is a point, as before.
    private var wordsWidth: CGFloat {
      let scale = window?.backingScaleFactor ?? 2
      return ceil(name.attributedStringValue.size().width * scale) / scale
    }
    private var chevronWidth: CGFloat { chevron.bounds.width > 0 ? chevron.bounds.width : 9 }

    override var fittingSize: NSSize {
      NSSize(width: 7 + 16 + 5 + wordsWidth + 5 + chevronWidth + 7, height: 16 + 6)
    }

    func show(_ profile: BrowserProfile, appearance: NSAppearance, scale: CGFloat) {
      let color = Self.color(profile.color)
      badge.backgroundColor = color.cgColor(in: appearance)
      initial.stringValue = profile.initial
      letterColor = NSColor.white.readable(on: color)
      name.stringValue = profile.name
      name.textColor = NSColor.labelColor.opacity(hovering ? 0.9 : 0.7)
      fadePieces()
      setAccessibilityLabel(profile.name)
      if let image = TwinSymbols.image("chevron.up.chevron.down", pointSize: 9, weight: .semibold, color: .secondaryLabelColor, appearance: appearance,
                                       scale: scale) {
        image.apply(to: chevron)
        chevron.bounds = CGRect(origin: .zero, size: image.size)
        chevronSymbol = image
      }
      needsLayout = true
    }

    /// `ProfileColor.color`: the tag colour of the same name.
    static func color(_ color: ProfileColor) -> NSColor {
      switch color {
      case .red: return .brandRed
      case .orange: return .brandOrange
      case .yellow: return Swatch.yellow
      case .green: return Swatch.green
      case .teal: return Swatch.teal
      case .blue: return Swatch.blue
      case .purple: return .brandPurple
      case .pink: return Swatch.pink
      }
    }

    override func layout() {
      super.layout()
      badge.frame = CGRect(x: 7, y: (bounds.height - 16) / 2, width: 16, height: 16)
      let iss = initial.intrinsicContentSize
      initial.frame = CGRect(x: badge.frame.midX - iss.width / 2, y: badge.frame.midY - iss.height / 2, width: iss.width, height: iss.height)
      let ns = name.intrinsicContentSize
      name.place(text: CGRect(x: badge.frame.maxX + 5, y: (bounds.height - ns.height) / 2, width: wordsWidth, height: ns.height))
      let slot = CGRect(x: badge.frame.maxX + 5 + wordsWidth + 5, y: 0, width: chevronWidth, height: bounds.height)
      if let chevronSymbol {
        // Centred as SwiftUI centres a symbol: by its picture's box, on a pixel (`Rendered.origin`). By its frame's middle
        // the ⇕ sat a pixel above today's (ink centre 197.4 px vs 198.4).
        chevron.frame = CGRect(origin: chevronSymbol.origin(centredIn: slot, scale: window?.backingScaleFactor ?? 2), size: chevronSymbol.size)
      } else {
        chevron.position = CGPoint(x: slot.midX, y: slot.midY)
      }
    }
    private var chevronSymbol: TwinSymbols.Rendered?

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovering = true; name.textColor = NSColor.labelColor.opacity(0.9); fadePieces() }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; name.textColor = NSColor.labelColor.opacity(0.7); fadePieces() }

    /// `.buttonStyle(.basic)`: today's label at 70 % (90 % hovered), and SwiftUI's `.opacity` reaches each piece on its
    /// own: the badge, its letter over it and the ⇕ each at that opacity, the name in its colour.
    /// The twin had only the name faded (the ⇕ read 148 for today's 109 in dark, 0.7 of it is 110).
    private func fadePieces() {
      let a: Float = hovering ? 0.9 : 0.7
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      badge.opacity = a
      chevron.opacity = a
      CATransaction.commit()
      // The letter's opacity in its colour (a fade by alphaValue rounds a level apart).
      initial.textColor = letterColor.opacity(Double(a))
    }
    private var letterColor: NSColor = .white
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { if isEnabledButton { action?() } }
  }
}

/// Shows the settings popover beside the title while its workspace is being edited, the sidebar on screen
/// (`WorkspaceTitleView`'s `.popover`): closed by a click outside (the attribute cleared), or by the attribute.
@MainActor
final class TwinWorkspaceSettingsPresenter: NSObject, NSPopoverDelegate {
  private let app: AppState
  private var popover: DewPopover?
  private var settings: TwinWorkspaceSettings?
  /// The popover's fill following the palette (`popoverFill`), while it's open.
  private var fillObservation: TwinObservation?
  /// Closed by a click outside it while still editing (the binding's `set(false)`): the title keeps when, so that click,
  /// on the title itself, doesn't open it again (`closedAt`). Told before the close cancels a new workspace.
  var onClosedByClick: (() -> Void)?

  init(app: AppState) {
    self.app = app
  }

  func update(anchor: NSView, workspace: Workspace?, sidebarShown: Bool) {
    let shows = workspace.map { $0.liveState.editingAttribute != nil } == true && sidebarShown && anchor.window != nil
    if shows, let workspace {
      if let settings, settings.workspace === workspace, let popover, popover.isShown {
        popover.contentSize = settings.fittingSize
        return
      }
      // The sidebar shown again (`sidebarShown`) is placed after this, from past the window's left edge: the popover opens
      // once the title is in the window's bounds (SwiftUI's presents it with the title on screen). NSPopover shows nothing
      // beside a view out there, and the settings never opened.
      guard Self.inWindow(anchor) else {
        openWhenPlaced(anchor: anchor, workspace: workspace)
        return
      }
      close()
      let view = TwinWorkspaceSettings(app: app, workspace: workspace)
      let controller = NSViewController()
      controller.view = view
      view.frame = CGRect(origin: .zero, size: view.fittingSize)
      let popover = DewPopover()
      // the whole title: its extensions' clicks go through (today's anchorClickPassesThrough).
      popover.anchorClickOnlyCloses = false
      popover.contentViewController = controller
      popover.contentSize = view.fittingSize
      popover.behavior = .transient
      popover.animates = app.preferences.enableAnimations
      popover.delegate = self
      popover.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
      self.popover = popover
      settings = view
      // The settings' own change (the icon picker opening or closing) sizes the popover, whichever observation runs first.
      view.fittingSizeChanged = { [weak self, weak view] in
        guard let self, let view, self.settings === view, let popover = self.popover, popover.isShown else { return }
        let size = view.fittingSize
        if popover.contentSize != size { popover.contentSize = size }
      }
      // Beside the title, on the page's side: leading with the sidebar on the right.
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: app.layout.sidebarOnRight ? .minX : .maxX)
      app.layout.showingLeftPanelPopover = true
      // `popoverFill`: the theme's background at the frame's glass fill, over the popover's arrow too. Kept up with the
      // palette as SwiftUI's fill is: read once as it opened, it kept the colours from before the new page's picture had
      // given the palette its own (the fill 1 level off in light, 2 in dark, in every capture of it).
      fillObservation?.cancel()
      fillObservation = nil
      if controller.view.superview != nil {
        let paint = { [weak self, weak content = controller.view] in
          guard let self, let content else { return }
          DewPopoverFill.paint(.frostFrom26(opaqueBefore26: true), DewPopoverFill.Colors(self.app.palette), under: content)
        }
        paint()
        fillObservation = TwinObservation(read: { [weak self] in
          guard let self else { return }
          _ = self.app.palette.background
          _ = self.app.palette.frameGlassFillOpacity(dark: true)
          _ = self.app.palette.frameGlassFillOpacity(dark: false)
        }, changed: { _ in paint() })
      }
    } else {
      close()
    }
  }

  /// The anchor's frame in its window reaches into the window's content (not parked past its left edge).
  private static func inWindow(_ anchor: NSView) -> Bool {
    guard let content = anchor.window?.contentView, !anchor.isHiddenOrHasHiddenAncestor else { return false }
    let rect = anchor.convert(anchor.bounds, to: nil)
    return rect.maxX > 0 && rect.intersects(content.convert(content.bounds, to: nil))
  }

  /// A retry pending for a title not yet placed (`update`), and how many turns it has left.
  private var placeRetry: Int?

  /// Asks again on the next turns, while the title is still being placed (about a second at most: a slide in is 0.3 s).
  private func openWhenPlaced(anchor: NSView, workspace: Workspace) {
    guard placeRetry == nil else { return }
    placeRetry = 20
    func retry() {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak anchor, weak workspace] in
        MainActor.assumeIsolated {
          guard let self, let left = self.placeRetry else { return }
          guard let anchor, let workspace, left > 0 else { self.placeRetry = nil; return }
          if Self.inWindow(anchor) {
            self.placeRetry = nil
            self.update(anchor: anchor, workspace: workspace, sidebarShown: self.app.layout.sidebarVisible)
          } else {
            self.placeRetry = left - 1
            retry()
          }
        }
      }
    }
    retry()
  }

  /// The title it's shown beside is about to leave the window (the sidebar swapping the column's title for the workspace
  /// row's, or back): closed here, before AppKit would close it for the title's move and that close count as a click
  /// outside, which cancels a new workspace still being named. The attribute stays, so the title taking over shows the
  /// settings again, as today's one view keeps its popover through the swap.
  func anchorWillLeave() { close(replaced: true) }

  private func close(replaced: Bool = false) {
    placeRetry = nil
    fillObservation?.cancel()
    fillObservation = nil
    guard let popover else { return }
    self.popover = nil
    settings?.popoverClosed(replaced: replaced)
    settings = nil
    popover.delegate = nil
    popover.performClose(nil)
    app.layout.showingLeftPanelPopover = false
  }

  /// AppKit closing it (a click outside, the transient close): as it starts, not once its fade ends, as today's binding
  /// setter is told: during the press, before the window gets it, so the release on the title or ⋯ sees `closedAt`
  /// (with the fade the release came first, and a new workspace's toggle cleared its attribute instead of cancelling it).
  func popoverWillClose(_ notification: Notification) {
    guard popover != nil else { return }
    let closed = settings
    settings = nil
    popover = nil
    app.layout.showingLeftPanelPopover = false
    // Closed by a click outside: the attribute goes too, and a new workspace nothing was put in is cancelled, before its
    // settings hear they closed (`popoverClosed`: a cancelled workspace's go with it).
    if let workspace = closed?.workspace, workspace.liveState.editingAttribute != nil {
      onClosedByClick?()
      TwinWorkspaceSettings.closedByClickOutside(workspace, app: app)
    }
    closed?.popoverClosed()
  }
}

/// The twin's name for what shared code (the E2E) calls on today's settings popover (Rows/WorkspaceViews.swift's
/// `WorkspaceSettingsPopover`): its statics are the twin's settings' own.
enum WorkspaceSettingsPopover {
  @discardableResult
  @MainActor static func closedByClickOutside(_ workspace: Workspace, app: AppState) -> Bool {
    TwinWorkspaceSettings.closedByClickOutside(workspace, app: app)
  }
}
