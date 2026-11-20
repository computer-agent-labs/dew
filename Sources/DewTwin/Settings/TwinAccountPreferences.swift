import AppKit
import DewCore

/// Settings › Account (`AccountPreferencesView`, in AppKit): signed in, who you are with "Log out" on the same row, "Bring
/// over your SigmaOS data" while there is some, the check-in's last error with "Retry"; signed out, "Sign in to Dew".
/// Then Sync (`SyncSettingsGroups`): the auto-sync tiles and, signed in, when this Mac last synced with "Sync now"; last,
/// signed in, "Delete account" (`DELETE /v1/me`, after a confirmation).
@MainActor
enum TwinAccountPreferences {
  /// The hand-made views a build hands back, kept while what they show is the same: the page builds again on an accent
  /// change and every 30 s, and a new profile row or grid would replace a Log out button or a tile under a press
  /// (today's rows keep their identity; its grid's tiles are keyed by option).
  @MainActor
  private final class Kept {
    var profileRow: (profile: DewAccount.Profile, view: TwinAccountProfileRow)?
    var grid: (selection: AutoSyncOptions, view: TwinAutoSyncGrid)?
  }

  static func page(env: CommandEnvironment, app: AppState) -> NSView {
    let kept = Kept()
    let page = TwinSettingsPage(app: app, id: "account") {
      guard let backend = env.backend else {
        return [TwinSettings.Group(title: nil, footer: nil, rows: [TwinSettings.Row(title: "Your account isn't available in this build.")])]
      }
      let account = backend.account
      var groups: [TwinSettings.Group] = []
      if account.isSignedIn, let profile = account.profile {
        groups += signedIn(profile, account: account, backend: backend, env: env, app: app, kept: kept)
        if let sync = backend.sync { groups.append(syncGroup(sync, signedIn: true, app: app, kept: kept)) }
        groups.append(deleteAccountGroup(profile, account: account, env: env))
      } else {
        groups.append(TwinSettings.Group(title: nil, footer: account.signedOutReason, rows: [
          TwinSettings.Row(title: "Sign in to Dew",
                           subtitle: "Sync your workspaces and pages across your Macs, and use Dew Agent. Your pages on this Mac stay as they are.",
                           control: .button(title: "Sign in", prominent: true, id: "account.signIn") {
                             // Over Settings, which stays on Account (2026-11-18); outside Settings, the card is the modal.
                             if let sheets = TwinPreferences.sheets(for: env) { sheets.signIn() } else { env.modals.present(.signIn) }
                           },
                           controlFrameID: "account.signIn"),
        ]))
        if let sync = backend.sync { groups.append(syncGroup(sync, signedIn: account.isSignedIn, app: app, kept: kept)) }
      }
      return groups
    }
    // "Last synced 3 min. ago" refreshes while shown (today's 30 s `TimelineView`).
    TwinRefresher.start(page, every: 30)
    return page
  }

  // MARK: Signed in

  private static func signedIn(_ profile: DewAccount.Profile, account: DewAccount, backend: DewBackend, env: CommandEnvironment,
                               app: AppState, kept: Kept) -> [TwinSettings.Group] {
    let profileRow: TwinAccountProfileRow
    if let row = kept.profileRow, row.profile == profile {
      profileRow = row.view
    } else {
      profileRow = TwinAccountProfileRow(app: app, profile: profile) { confirmLogOut(account, env: env) }
      kept.profileRow = (profile, profileRow)
    }
    var groups = [TwinSettings.Group(title: nil, footer: nil, rows: [
      TwinSettings.Row(title: profile.name, custom: { _ in (profileRow, 60) }),
    ])]
    if SigmaOSOffer.hasSomethingToBringOver(backend) {
      groups.append(TwinSettings.Group(title: nil, footer: nil, rows: [
        TwinSettings.Row(title: "Bring over your SigmaOS data", subtitle: SigmaOSOffer.message(backend),
                         control: .button(title: "Bring over", prominent: false, id: "account.importSigmaOS") {
                           Task { await backend.bringOverSigmaOS() }
                         }, controlFrameID: "account.importSigmaOS"),
      ]))
    }
    // Only after an error, so an hourly check-in doesn't resize the tab; a retry shows its progress in the same row.
    if account.lastError != nil {
      let title = account.isCheckingIn ? "Checking your account…" : "Couldn't check your account"
      let row = account.isCheckingIn
        ? TwinSettings.Row(title: title, subtitle: nil, control: .spinner)
        : TwinSettings.Row(title: title, subtitle: account.lastError,
                           control: .button(title: "Retry", prominent: false, id: "account.retry") { Task { await account.checkIn() } })
      groups.append(TwinSettings.Group(title: nil, footer: nil, rows: [row]))
    }
    return groups
  }

  private static func confirmLogOut(_ account: DewAccount, env: CommandEnvironment) {
    let modals = env.modals
    // Over Settings: Settings stays, on Account, signed out or not (it closed, and Cancel opened it again).
    if let sheets = TwinPreferences.sheets(for: env) {
      sheets.ask("logOut", AlertCatalogue.logOut(activeDownloads: env.context.activeDownloadCount, logOut: { account.logOut() }, cancel: {}))
      return
    }
    modals.present(.sensitiveOperation(AlertCatalogue.logOut(activeDownloads: env.context.activeDownloadCount, logOut: {
      account.logOut()
      modals.dismiss()
    }, cancel: { modals.present(.accountPreferences(.account)) })))
  }

  // MARK: Delete account

  /// Last on the page, under Sync: deletes the account from Dew's servers after a confirmation (`DELETE /v1/me`); a spinner
  /// while it does.
  private static func deleteAccountGroup(_ profile: DewAccount.Profile, account: DewAccount, env: CommandEnvironment) -> TwinSettings.Group {
    let subtitle = "Delete your Dew account and everything synced with it from Dew's servers. Your workspaces and pages on this Mac stay."
    let row = account.isDeletingAccount
      ? TwinSettings.Row(title: "Delete account", subtitle: subtitle, control: .spinner)
      : TwinSettings.Row(title: "Delete account", subtitle: subtitle,
                         control: .button(title: "Delete account", prominent: false, id: "account.delete") {
                           confirmDelete(profile, account: account, env: env)
                         }, controlFrameID: "account.delete")
    return TwinSettings.Group(title: nil, footer: nil, rows: [row])
  }

  private static func confirmDelete(_ profile: DewAccount.Profile, account: DewAccount, env: CommandEnvironment) {
    let modals = env.modals
    let downloads = env.context.activeDownloadCount
    // Over Settings, as Log out: Settings stays on Account, signed out once it's done.
    if let sheets = TwinPreferences.sheets(for: env) {
      sheets.ask("deleteAccount", AlertCatalogue.deleteAccount(email: profile.email, activeDownloads: downloads,
                                                               delete: { deleteAccount(account, env: env) }, cancel: {}))
      return
    }
    modals.present(.sensitiveOperation(AlertCatalogue.deleteAccount(email: profile.email, activeDownloads: downloads, delete: {
      modals.present(.accountPreferences(.account))
      deleteAccount(account, env: env)
    }, cancel: { modals.present(.accountPreferences(.account)) })))
  }

  private static func deleteAccount(_ account: DewAccount, env: CommandEnvironment) {
    let context = env.context
    Task { @MainActor in
      do {
        try await account.deleteAccount()
        context.showToast(ToastRequest(title: "Your Dew account was deleted", subtitle: "Your workspaces and pages stay on this Mac.",
                                       icon: "person.crop.circle.badge.xmark", sentiment: .positive))
      } catch {
        context.showToast(ToastRequest(title: "Couldn't delete your account", subtitle: DewAccount.message(error),
                                       icon: "exclamationmark.triangle.fill", sentiment: .negative))
      }
    }
  }

  // MARK: Sync

  private static func syncGroup(_ sync: SyncService, signedIn: Bool, app: AppState, kept: Kept) -> TwinSettings.Group {
    // Made when the choice changes (after the click that changed it), not on each build or call of the size closure.
    let selection = sync.autoSync
    let grid: TwinAutoSyncGrid
    if let kept = kept.grid, kept.selection == selection {
      grid = kept.view
    } else {
      grid = TwinAutoSyncGrid(app: app, selection: selection, idPrefix: "preferences.sync.tile") { sync.setAutoSync($0, showNotification: false) }
      kept.grid = (selection, grid)
    }
    var rows = [TwinSettings.Row(title: "Sync", custom: { width in (grid, grid.height(width: width)) })]
    if signedIn {
      let title: String
      if sync.status.isSyncing {
        title = "Syncing…"
      } else if let last = sync.lastSync {
        title = "Last synced \(SyncService.relative(last, now: Date()))"
      } else {
        title = "Not synced yet"
      }
      var row = TwinSettings.Row(title: title, subtitle: sync.lastError,
                                 control: .button(title: "Sync now", prominent: true, id: "sync.syncNow") { Task { await sync.syncNow() } })
      row.controlDisabled = sync.status.isSyncing || sync.autoSync.isEmpty
      rows.append(row.tagged(app: app, accessibility: "preferences.sync.status", controlFrame: "preferences.sync.syncNow"))
    }
    return TwinSettings.Group(title: "Sync", footer: sync.autoSync.isEmpty ? "Syncing is off on this Mac. Pick what to sync above to turn it on."
                                : "Changes reach your other Macs within seconds.", rows: rows)
  }
}

/// The profile row: the picture or letter avatar (40 pt), the name (15 pt semibold) over the email (copied by a click,
/// a clipboard after it while hovered) and "· Signed in with …", and "Log out" at the end.
@MainActor
final class TwinAccountProfileRow: NSView {
  private let app: AppState
  private let profile: DewAccount.Profile
  private let avatar = TwinStillLayer()
  private let name = TwinLabel(labelWithString: "")
  private let email: TwinCopyField
  private let method = TwinLabel(labelWithString: "")
  private let logOut = TwinStandardButton()
  private let logOutLabel = TwinLabel(labelWithString: "Log out")

  init(app: AppState, profile: DewAccount.Profile, logOut action: @escaping () -> Void) {
    self.app = app
    self.profile = profile
    email = TwinCopyField(text: profile.email, app: app)
    super.init(frame: .zero)
    wantsLayer = true
    avatar.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    avatar.cornerRadius = 20
    avatar.masksToBounds = true
    avatar.contentsGravity = .resizeAspectFill
    layer?.addSublayer(avatar)
    name.font = .systemFont(ofSize: 15, weight: .semibold)
    name.stringValue = profile.name.isEmpty ? profile.email : profile.name
    name.lineBreakMode = .byTruncatingTail
    E2EViewFramesTwin.tag(name, "account.name")
    addSubview(name)
    addSubview(email)
    method.font = TwinSettings.subtitleFont
    method.stringValue = profile.signInMethod.map { " · Signed in with \($0.displayName)" } ?? ""
    addSubview(method)
    logOutLabel.font = TwinSettings.titleFont
    logOut.content.addSubview(logOutLabel)
    logOut.action = action
    logOut.setAccessibilityLabel("Log out")
    logOut.setAccessibilityIdentifier("preferences.button.account.logOut")
    E2EViewFramesTwin.tag(logOut, "preferences.button.account.logOut")
    E2EViewFramesTwin.tag(logOut, "account.logOut")
    addSubview(logOut)
    if let url = profile.profileURL {
      TwinAvatarImages.load(url) { [weak self] _ in self?.needsLayout = true }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let size: CGFloat = 40
    avatar.frame = CGRect(x: 14, y: (bounds.height - size) / 2, width: size, height: size)
    if let url = profile.profileURL, let image = TwinAvatarImages.cached(url) {
      // The picture fills the circle (a first layout before it came drew the letter, unclipped).
      avatar.contents = image
      avatar.contentsScale = scale
      avatar.contentsGravity = .resizeAspectFill
      avatar.masksToBounds = true
    } else if let letter = TwinSymbols.image(profile.initialSymbol, pointSize: size, weight: .regular,
                                             color: Self.tint(for: profile.email), appearance: appearance, scale: scale) {
      // The letter keeps its own size, centred in the 40 pt frame (unclipped).
      avatar.contents = letter.image
      avatar.contentsScale = letter.scale
      avatar.contentsGravity = .center
      avatar.masksToBounds = false
    }
    // Log out: `SettingsButton` (title font, 4 + 10 pt in, 2 pt above and below; secondary at 30 %).
    let ls = logOutLabel.intrinsicContentSize
    let bs = CGSize(width: ls.width - 4 + 8 + 20, height: ls.height + 4)
    logOut.color = NSColor.secondaryLabelColor.opacity(0.3)
    logOut.hoveredColor = NSColor.secondaryLabelColor.opacity(0.2)
    logOut.frame = CGRect(x: bounds.width - 14 - bs.width, y: (bounds.height - bs.height) / 2, width: bs.width, height: bs.height)
    logOutLabel.frame = CGRect(x: (bs.width - ls.width) / 2, y: (bs.height - ls.height) / 2, width: ls.width, height: ls.height)
    // The two lines beside the avatar, 3 pt apart, centred on it.
    let lead = avatar.frame.maxX + 12
    let end = logOut.frame.minX - 8
    let ns = name.intrinsicContentSize
    let es = email.fittingSize
    method.textColor = TwinSettings.secondaryText
    let ms = method.intrinsicContentSize
    let line2 = max(es.height, ms.height)
    let top = (bounds.height - ns.height - 3 - line2) / 2
    name.frame = CGRect(x: lead - 2, y: top, width: min(ns.width, max(0, end - lead + 4)), height: ns.height)
    email.frame = CGRect(x: lead, y: top + ns.height + 3 + (line2 - es.height) / 2, width: es.width, height: es.height)
    method.frame = CGRect(x: email.frame.maxX - 2, y: top + ns.height + 3 + (line2 - ms.height) / 2,
                          width: min(ms.width, max(0, end - email.frame.maxX + 2)), height: ms.height)
  }

  /// `AccountAvatar.tint(for:)`: one of nine tag colours by `strHash(email) % 9`, on NSColor.
  static func tint(for email: String) -> NSColor {
    let names = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "quick"]
    switch names[abs(DewAccount.Profile.strHash(email) % names.count)] {
    case "red": return .brandRed
    case "orange": return .brandOrange
    case "yellow": return Swatch.yellow
    case "green": return Swatch.green
    case "teal": return Swatch.teal
    case "purple": return .brandPurple
    case "pink": return Swatch.pink
    case "quick": return .labelColor
    default: return Swatch.blue.highlighted(.low)
    }
  }
}

/// Builds a settings page again every few seconds while it's on screen, until it's gone.
@MainActor
final class TwinRefresher: NSObject {
  private weak var page: TwinSettingsPage?
  private var timer: Timer?

  static func start(_ page: TwinSettingsPage, every interval: TimeInterval) {
    let refresher = TwinRefresher()
    refresher.page = page
    refresher.timer = Timer.scheduledTimer(timeInterval: interval, target: refresher, selector: #selector(tick), userInfo: nil, repeats: true)
  }

  @objc private func tick() {
    guard let page else {
      timer?.invalidate()
      timer = nil
      return
    }
    if page.window != nil { page.reload() }
  }
}

/// The account's picture, fetched once per address (`AsyncImage`).
@MainActor
enum TwinAvatarImages {
  private static var images: [URL: CGImage] = [:]
  private static var loading: Set<URL> = []

  static func cached(_ url: URL) -> CGImage? { images[url] }

  static func load(_ url: URL, done: @escaping @MainActor (CGImage?) -> Void) {
    if let image = images[url] { return done(image) }
    guard !loading.contains(url) else { return }
    loading.insert(url)
    Task {
      let data = try? await URLSession.shared.data(from: url).0
      let image = data.flatMap { NSImage(data: $0) }?.cgImage(forProposedRect: nil, context: nil, hints: nil)
      loading.remove(url)
      if let image { images[url] = image }
      done(image)
    }
  }
}

/// The email as `AccountInfoRow(compact: true)` shows it: the value in the subtitle's grey; while hovered a 10 % grey fill
/// (r5) and a clipboard 5 pt after it (40 %), a click copies it and shows a ✓ for 1.5 s (fast snap).
@MainActor
final class TwinCopyField: NSView {
  private let label = TwinLabel(labelWithString: "")
  private let icon = TwinStillLayer()
  private let fill = TwinStillLayer()
  private var hovering = false
  /// The hover as last laid out: only a change of it eases, as today's `.animationWrapper(.fastSnap, value: hovered)`.
  private var shownHovering: Bool?
  /// The clipboard's symbol as last laid out, nil while it's hidden: a new one, or showing or hiding it, crossfades (on a
  /// hover change).
  private var shownSymbol: String?
  private var copied = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?

  init(text: String, app: AppState? = nil) {
    super.init(frame: .zero)
    tip = TwinToolTip(on: self, app: app, text: { "Copy" })  // `.dewToolTip("Copy")`
    wantsLayer = true
    fill.cornerRadius = 5
    fill.cornerCurve = .continuous
    layer?.addSublayer(fill)
    label.font = TwinSettings.subtitleFont
    label.stringValue = text
    addSubview(label)
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel("Copy \(text)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var symbol: String { copied ? "checkmark" : hovering ? "clipboard.fill" : "clipboard" }

  private var glyph: TwinSymbols.Rendered? {
    TwinSymbols.image(symbol, pointSize: 10, weight: .medium, color: .secondaryLabelColor,
                      appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
  }

  private var showsIcon: Bool { hovering || copied }

  override var fittingSize: NSSize {
    let ls = label.intrinsicContentSize
    let g = showsIcon ? (glyph?.size ?? .zero) : .zero
    return NSSize(width: ls.width - 4 + (showsIcon ? 5 + g.width : 0), height: max(ls.height, g.height))
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    // Only when the hover changed: a theme switch or any other layout gives the new colour at once (today's ease is
    // tied to the hover alone), as does the first layout.
    let hoverChanged = shownHovering.map { $0 != hovering } ?? false
    shownHovering = hovering
    let motion = hoverChanged ? AnimationPolicy.app(.fastSnap) : nil
    TwinLayerMotion.replace(fill, "backgroundColor", to: NSColor.secondaryLabelColor.opacity(hovering ? 0.1 : 0).cgColor(in: appearance), animation: motion)
    fill.frame = bounds
    label.textColor = TwinSettings.secondaryText
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: -2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
    let shows = showsIcon
    let g = shows ? glyph : nil
    let now = g == nil ? nil : symbol
    let opacity: CGFloat = hovering ? 0.4 : 0.2
    let icon = self.icon, size = bounds.size
    let place = {
      icon.isHidden = g == nil
      guard let g else { return }
      icon.contents = g.image
      icon.contentsScale = g.scale
      icon.frame = CGRect(x: size.width - g.size.width, y: (size.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
    // The clipboard coming (and filling) as it's hovered fades in on the hover's fast snap, as today's (`if hovered ||
    // copied` inside that spring: an opacity insertion and removal): the icon's layer fades in, out (a copy of it as it
    // showed) or across to the new symbol on the spring itself; the fill and the label keep their own changes. The same
    // symbol (the ✓) only moves its opacity.
    if let motion, now != shownSymbol {
      TwinLayerMotion.crossfade(icon, animation: motion) {
        place()
        icon.opacity = Float(opacity)
      }
    } else {
      place()
      if g != nil { TwinLayerMotion.set(icon, "opacity", to: opacity, animation: motion) }
    }
    shownSymbol = now
  }

  private func resize() {
    let size = fittingSize
    frame.size = size
    superview?.needsLayout = true
    needsLayout = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; resize() }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; resize() }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(label.stringValue, forType: .string)
    copied = true
    resize()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      self?.copied = false
      self?.resize()
    }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// The auto-sync tiles (`AutoSyncGrid` with `PrefGridTile`): Workspaces & Pages, Cookies, and a greyed-out Incognito
/// ("Never synced", 45 %), in a row of three 10 pt apart. A tile: its icon (28 pt), title (14 pt medium) and text
/// (light, grey), 10 pt in and 15 pt above and below, on the theme's background at 70 % with the accent at 40 % when
/// chosen (20 % while hovered), r10.
@MainActor
final class TwinAutoSyncGrid: NSView {
  private let app: AppState
  private var tiles: [Tile] = []
  /// Round the grid: Settings' row padding (14 × 10) by default. The auto-sync modal's `AutoSyncGrid` has none, only its
  /// 1 pt inset (`.padding(1)`).
  var padding = NSSize(width: 14, height: 10)
  /// Between the tiles: `GridItem`'s default 8 pt, in Settings and the auto-sync modal alike (their `LazyVGrid(spacing: 10)`
  /// sets the ROW spacing; the modal's tiles were 166 pt for today's 177).
  var columnSpacing: CGFloat = 8

  init(app: AppState, selection: AutoSyncOptions, idPrefix: String, select: @escaping (AutoSyncOptions) -> Void) {
    self.app = app
    super.init(frame: .zero)
    for option in AutoSyncOptions.tiles {
      let tile = option.tile
      let view = Tile(app: app, icon: .emoji(tile.icon), title: tile.title, text: tile.text, selected: selection.contains(option)) {
        select(selection.toggling(option))
      }
      view.setAccessibilityIdentifier("\(idPrefix).\(tile.title)")
      E2EViewFramesTwin.tag(view, "\(idPrefix).\(tile.title)")
      tiles.append(view)
    }
    let incognito = Tile(app: app, icon: .image(DewSymbol.incognito.rawValue), title: "Incognito", text: "Never synced", selected: false, action: nil)
    // `.disabled(true).opacity(0.45)` on a `.dewPlain` (system `.plain`) button, which draws a disabled label at about half
    // opacity too: the tile comes to ~22.5 % (measured: its title 203 on 250, the twin's 45 % drew 154).
    incognito.alphaValue = 0.45 * 0.5
    incognito.setAccessibilityIdentifier("\(idPrefix).Incognito")
    E2EViewFramesTwin.tag(incognito, "\(idPrefix).Incognito")
    tiles.append(incognito)
    for t in tiles { addSubview(t) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The row's height at `width` (the row padding, 14 × 10, and the grid's 1 pt inset).
  func height(width: CGFloat) -> CGFloat {
    let w = tileWidth(width)
    return padding.height + 1 + (tiles.map { $0.height(width: w) }.max() ?? 0) + 1 + padding.height
  }

  private func tileWidth(_ width: CGFloat) -> CGFloat {
    max(150, (width - 2 * padding.width - 2 - CGFloat(tiles.count - 1) * columnSpacing) / CGFloat(tiles.count))
  }

  override func layout() {
    super.layout()
    let w = tileWidth(bounds.width)
    let h = tiles.map { $0.height(width: w) }.max() ?? 0
    for (k, t) in tiles.enumerated() {
      // Each tile's edges on the pixel grid, as SwiftUI's flexible columns land (233, 232, 233 pt where the share is 232.67).
      let scale = window?.backingScaleFactor ?? 2
      let minX = padding.width + 1 + CGFloat(k) * (w + columnSpacing)
      let left = (minX * scale).rounded() / scale, right = ((minX + w) * scale).rounded() / scale
      t.frame = CGRect(x: left, y: padding.height + 1, width: right - left, height: h)
    }
  }

  @MainActor
  final class Tile: NSView {
    enum Icon { case emoji(String), image(String) }
    private let app: AppState
    private let selected: Bool
    private let action: (() -> Void)?
    private let icon = TwinStillLayer()
    /// The accent over the background while chosen or hovered.
    private let tint = TwinStillLayer()
    private let iconSpec: Icon
    private let title = TwinWrapLabel(wrappingLabelWithString: "")
    private let text = TwinWrapLabel(wrappingLabelWithString: "")
    private var hovering = false
    private var tracking: NSTrackingArea?
    /// The background and accent, read while in a window (layout reads only these): the auto-sync modal's tiles had
    /// nothing observing the palette.
    private let colorFeed = TwinPaletteFeed()

    init(app: AppState, icon: Icon, title: String, text: String, selected: Bool, action: (() -> Void)?) {
      self.app = app
      self.selected = selected
      self.action = action
      iconSpec = icon
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 10
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      tint.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(tint)
      self.icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(self.icon)
      self.title.font = .systemFont(ofSize: 14, weight: .medium)
      self.title.alignment = .center
      self.title.stringValue = title
      // `wrappingLabelWithString` makes a selectable field: a press on the words (the tile's middle, where a click lands)
      // started a text selection that kept the mouse-up, so the tile never toggled. Today's
      // tile is a Button: its words aren't selectable, and the whole tile takes the click (`hitTest`).
      self.title.isSelectable = false
      addSubview(self.title)
      self.text.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .light)
      self.text.alignment = .center
      self.text.stringValue = text
      self.text.isSelectable = false
      addSubview(self.text)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(title)
      // `.accessibilityAddTraits(.isSelected)`.
      setAccessibilitySelected(selected)
      TwinPointer.button(self) { [weak self] in self?.action != nil }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The whole tile takes the press, as today's `Button`: its labels never do.
    override func hitTest(_ point: NSPoint) -> NSView? {
      // `point` is in the superview's points, as `frame`.
      !isHidden && frame.contains(point) ? self : nil
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      colorFeed.follow(self, app: app)
    }

    func height(width: CGFloat) -> CGFloat {
      let inner = NSSize(width: width - 20 + 4, height: .greatestFiniteMagnitude)
      let th = ceil(title.sizeThatFits(inner).height)
      let xh = ceil(text.sizeThatFits(inner).height)
      return 15 + 28 + 8 + th + 8 + xh + 15
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      layer?.backgroundColor = colorFeed.colors.background.opacity(0.7).cgColor(in: appearance)
      tint.frame = bounds
      tint.backgroundColor = colorFeed.colors.accent.opacity(selected ? 0.4 : hovering ? 0.2 : 0).cgColor(in: appearance)
      // The icon at its own size, centred in a 28 pt line.
      var image: CGImage?
      var size = CGSize.zero
      switch iconSpec {
      case let .emoji(glyph):
        let string = NSAttributedString(string: glyph, attributes: [.font: NSFont.systemFont(ofSize: 28)])
        size = string.size()
        image = TwinRaster.draw(size: size, scale: scale, appearance: appearance) { string.draw(at: .zero) }
      case let .image(name):
        if let ns = DewImage.nsImage(named: name) {
          size = CGSize(width: 28 * ns.size.width / max(1, ns.size.height), height: 28)
          image = TwinRaster.draw(size: size, scale: scale, appearance: appearance) {
            TwinTint.draw(ns, in: NSRect(origin: .zero, size: size), color: NSColor.labelColor)
          }
        }
      }
      icon.contents = image
      icon.contentsScale = scale
      icon.frame = CGRect(x: (bounds.width - size.width) / 2, y: 15 + (28 - size.height) / 2, width: size.width, height: size.height)
      let inner = NSSize(width: bounds.width - 20 + 4, height: .greatestFiniteMagnitude)
      title.textColor = .labelColor
      text.textColor = .secondaryLabelColor
      let th = ceil(title.sizeThatFits(inner).height)
      let xh = ceil(text.sizeThatFits(inner).height)
      title.frame = CGRect(x: 8, y: 15 + 28 + 8, width: inner.width, height: th)
      text.frame = CGRect(x: 8, y: title.frame.maxY + 8, width: inner.width, height: xh)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard action != nil else { return }
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      guard let action, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      action()
    }
  }
}

extension TwinSettings.Row {
  /// This row with the ids today's row has: `.e2eFrame(frame)` on the row, `.accessibilityIdentifier(accessibility)` on
  /// it, and `controlFrame` on its button (`Sync now`'s `.e2eFrame`). The kit's own row carries them, so the row stays
  /// the group's: a value change refreshes it in place (its switch slides) instead of building the page again.
  func tagged(app: AppState, frame: String? = nil, accessibility: String? = nil, controlFrame: String? = nil) -> TwinSettings.Row {
    var row = self
    if let frame { row.frameID = frame }
    if let accessibility { row.accessibilityID = accessibility }
    if let controlFrame { row.controlFrameID = controlFrame }
    return row
  }
}
