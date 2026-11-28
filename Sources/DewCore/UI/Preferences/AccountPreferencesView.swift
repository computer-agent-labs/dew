import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Account: avatar, name, email with "Signed in with …", "Log out" (with a confirmation); "Bring over your
/// SigmaOS data" while SigmaOS is on this Mac and something of it hasn't come over (`SigmaOSOffer`); the check-in's last error
/// with "Retry"; then Sync (with "Restore a previous version"); last, "Delete account" (`DELETE /v1/me`, after a confirmation). Signed in, their member card
/// stands on the left and those groups scroll beside it (Arc's Settings). Signed out: the one way in
/// ("Sign in"), for Sync and Dew Agent too. No membership: Dew has no plans (2026-10-30).
struct AccountPreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  @Environment(\.settingsSheets) private var sheets
  @Environment(\.memberCardLogo) private var cardLogo
  @Environment(\.colorScheme) private var colorScheme
  /// The Share button's own view, for the share menu to open from.
  @State private var shareAnchor = ShareAnchor.Box()

  var body: some View {
    if let backend = env.backend {
      let account = backend.account
      let profile = account.isSignedIn ? account.profile : nil
      // The card only with a user id: before the check-in brings it (an old cached profile), none, so never a
      // stand-in mascot. One page either way, so its scroll position survives the card arriving.
      let cardFor = profile.flatMap { profile in profile.userID.flatMap { $0.isEmpty ? nil : (profile, $0) } }
      HStack(alignment: .top, spacing: cardFor == nil ? 0 : Self.cardGap) {
        if let card = cardFor {
          memberCard(card.0, userID: card.1)
        }
        SettingsPage(id: "account") {
          if let profile {
            signedIn(profile, account: account, backend: backend)
            if let sync = backend.sync {
              SyncSettingsGroups(backend: backend, sync: sync,
                                 minimumTileWidth: cardFor == nil ? AutoSyncGrid.defaultMinimumTileWidth : Self.narrowTileWidth, env: env)
            }
            deleteAccountGroup(profile, account: account)
          } else {
            signedOut(account)
            // What to sync and the local backups stay reachable signed out (restoring needs no account). Signed in
            // before the check-in brought the profile: the cloud row too.
            if let sync = backend.sync {
              SyncSettingsGroups(backend: backend, sync: sync, signedIn: account.isSignedIn)
            }
          }
        }
      }
    } else {
      PreferencesPlaceholder(text: "Your account isn't available in this build.")
    }
  }

  // MARK: Signed in

  /// Signed in (settings redesign, 2026-10-30): who you are with "Log out" on the same row, then the membership as
  /// rows with "Upgrade" / "Manage" on the plan's row (was a big avatar, a plan column and two full-width buttons).
  @ViewBuilder
  private func signedIn(_ profile: DewAccount.Profile, account: DewAccount, backend: DewBackend) -> some View {
    SettingsGroup {
      HStack(spacing: 12) {
        AccountAvatar(profile: profile, size: Self.avatarSize)
        VStack(alignment: .leading, spacing: 3) {
          Text(profile.name.trimmingCharacters(in: .whitespaces).isEmpty ? profile.email : profile.name)
            .font(.system(size: 15, weight: .semibold))
            // One line beside the card: a long email loses its middle, not its end.
            .lineLimit(1)
            .truncationMode(.middle)
            .e2eFrame("account.name")
          // Always one line, so the row keeps its height: a long email (beside the member card) loses its middle
          // first; the sign-in method stays whole.
          HStack(spacing: 0) {
            AccountInfoRow(title: "", text: profile.email, copyable: true, compact: true)
              .layoutPriority(-1)
            if let method = profile.signInMethod {
              Text(" · Signed in with \(method.displayName)")
                .font(SettingsMetrics.subtitleFont)
                .foregroundColor(SettingsMetrics.secondaryText)
                .fixedSize()
            }
          }
        }
        Spacer(minLength: 8)
        SettingsButton("Log out", id: "account.logOut") { confirmLogOut(account) }
          .e2eFrame("account.logOut")
      }
      .settingsRowPadding()
    }
    if SigmaOSOffer.hasSomethingToBringOver(backend) {
      SettingsGroup {
        SettingsRow("Bring over your SigmaOS data", subtitle: SigmaOSOffer.message(backend)) {
          SettingsButton("Bring over", id: "account.importSigmaOS") { Task { await backend.bringOverSigmaOS() } }
            .e2eFrame("account.importSigmaOS")
        }
      }
    }
    // Only after an error, so an hourly check-in doesn't resize the tab; a retry shows its progress in the same row.
    if account.lastError != nil {
      SettingsGroup {
        SettingsRow(account.isCheckingIn ? "Checking your account…" : "Couldn't check your account",
                    subtitle: account.isCheckingIn ? nil : account.lastError) {
          if account.isCheckingIn {
            ProgressView().controlSize(.small)
          } else {
            SettingsButton("Retry", id: "account.retry") { Task { await account.checkIn() } }
          }
        }
      }
    }
  }

  /// The letter avatar or picture, at the size of the row's two lines of text.
  static let avatarSize: CGFloat = 40

  /// Their member card (Welcome's, as in Arc's Settings): pinned at the top-left, level with the first group, while the
  /// groups scroll beside it. Its look is the account's own (`MemberMascot.look(for:)`).
  private func memberCard(_ profile: DewAccount.Profile, userID: String) -> some View {
    let name = MemberCard.name(for: profile), look = MemberMascot.look(for: userID)
    // 12 between the card and its buttons: 4 + 424 + 12 + 28 = 468 fits the 470 pt page.
    return VStack(spacing: 12) {
      MemberCard(name: name, memberSince: profile.createdAt, look: look, idPrefix: "account")
        .frame(width: MemberCard.size.width, height: MemberCard.size.height)
        .e2eFrame("account.memberCard")
      // Share and download, as under Arc's card: a picture of the card, in this window's look.
      // The Settings rows' own buttons (Log out, Delete account): the same bordered look and padding, icons only, each
      // named in its tooltip.
      HStack(spacing: 8) {
        cardButton("square.and.arrow.up", "Share your member card", id: "account.card.share") {
          share(name: name, memberSince: profile.createdAt, look: look)
        }
        .background(ShareAnchor(box: shareAnchor))
        cardButton("doc.on.doc", "Copy your member card", id: "account.card.copy") {
          copy(name: name, memberSince: profile.createdAt, look: look)
        }
        cardButton("arrow.down.to.line", "Save your member card", id: "account.card.download") {
          download(name: name, memberSince: profile.createdAt, look: look)
        }
      }
    }
    .padding(.top, 4)
    .frame(height: SettingsMetrics.pageHeight, alignment: .top)
  }

  private func cardButton(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .frame(width: 16, height: 16)
    }
    .buttonStyle(Self.cardButtonStyle)
    .fixedSize()
    .dewToolTip(label)
    .accessibilityLabel(label)
    .e2eFrame(id)
  }

  /// The Settings buttons' fill and corner, with the same 6 pt all round the icon: 28 pt squares.
  private static var cardButtonStyle: StandardButtonStyle {
    var style = StandardButtonStyle.simple(.secondary, slim: true)
    style.horizontalPadding = 6
    style.verticalPadding = 6
    return style
  }

  /// The picture on the clipboard, as a PNG and an image, for pasting into a message or a doc.
  private func copy(name: String, memberSince: Date?, look: MemberLook) {
    guard let png = cardPNG(name: name, memberSince: memberSince, look: look), let image = NSImage(data: png) else {
      return cardFailed(nil, verb: "copy")
    }
    let board = NSPasteboard.general
    board.clearContents()
    guard board.writeObjects([image]), board.setData(png, forType: .png) else { return cardFailed(nil, verb: "copy") }
    env.context.showToast(ToastRequest(title: "Copied your member card", icon: "doc.on.doc", sentiment: .positive))
  }

  private func cardPNG(name: String, memberSince: Date?, look: MemberLook) -> Data? {
    MemberCard.png(name: name, memberSince: memberSince, look: look, dark: colorScheme == .dark, logo: cardLogo)
  }

  /// The share menu from the Share button, with the card as a named PNG file.
  private func share(name: String, memberSince: Date?, look: MemberLook) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dew member card", isDirectory: true)
    let url = folder.appendingPathComponent(MemberCard.fileName(for: name))
    do {
      guard let png = cardPNG(name: name, memberSince: memberSince, look: look) else { throw CocoaError(.fileWriteUnknown) }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try png.write(to: url, options: .atomic)
    } catch {
      return cardFailed(error, verb: "share")
    }
    guard let anchor = shareAnchor.view else { return }
    NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
  }

  /// Saved where downloads go (Settings › General › Save downloads to); "Ask each time" asks where, starting in Downloads.
  private func download(name: String, memberSince: Date?, look: MemberLook) {
    guard let png = cardPNG(name: name, memberSince: memberSince, look: look) else { return cardFailed(CocoaError(.fileWriteUnknown)) }
    let fileName = MemberCard.fileName(for: name)
    let url: URL
    // A folder that's gone (moved, an unplugged drive) asks too.
    if let folder = env.context.downloadsFolder, FileManager.default.fileExists(atPath: folder.path) {
      url = MemberCard.freeURL(in: folder, fileName: fileName)
    } else {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.png]
      panel.nameFieldStringValue = fileName
      panel.directoryURL = Preferences.defaultDownloadsFolder
      guard panel.runModal() == .OK, let chosen = panel.url else { return }
      url = chosen
    }
    do {
      try png.write(to: url, options: .atomic)
    } catch {
      return cardFailed(error)
    }
    env.context.showToast(ToastRequest(title: "Saved your member card", subtitle: url.lastPathComponent, icon: "arrow.down.circle",
                                       sentiment: .positive, revealURL: url))
  }

  private func cardFailed(_ error: Error?, verb: String = "save") {
    env.context.showToast(ToastRequest(title: "Couldn't \(verb) your member card",
                                       subtitle: error?.localizedDescription,
                                       icon: "exclamationmark.triangle.fill", sentiment: .negative))
  }

  /// From the card to the groups: a group's own spacing.
  static let cardGap = SettingsMetrics.groupSpacing
  /// Sync's tiles beside the card: three across the narrower column (744 − 256 − 24 = 464 pt; 436 inside the row).
  static let narrowTileWidth: CGFloat = 130
  private func confirmLogOut(_ account: DewAccount) {
    let modals = env.modals
    // Over Settings: Settings stays, on Account, signed out or not (it closed, and Cancel opened it again).
    if let sheets {
      sheets.ask("logOut", AlertCatalogue.logOut(activeDownloads: env.context.activeDownloadCount, logOut: { account.logOut() }, cancel: {}))
      return
    }
    modals.present(.sensitiveOperation(AlertCatalogue.logOut(activeDownloads: env.context.activeDownloadCount, logOut: {
      account.logOut()
      modals.dismiss()
    }, cancel: { modals.present(.accountPreferences(.account)) })))
  }

  // MARK: Delete account

  /// Last on the page, under Sync: deletes the account from Dew's servers after a confirmation (`DELETE /v1/me`).
  private func deleteAccountGroup(_ profile: DewAccount.Profile, account: DewAccount) -> some View {
    SettingsGroup {
      SettingsRow("Delete account", subtitle: "Delete your Dew account and everything synced with it from Dew's servers. Your workspaces and pages on this Mac stay.") {
        if account.isDeletingAccount {
          ProgressView().controlSize(.small)
        } else {
          SettingsButton("Delete account", id: "account.delete") { confirmDelete(profile, account: account) }
            .e2eFrame("account.delete")
        }
      }
    }
  }

  private func confirmDelete(_ profile: DewAccount.Profile, account: DewAccount) {
    let modals = env.modals
    let downloads = env.context.activeDownloadCount
    // Over Settings, as Log out: Settings stays on Account, signed out once it's done.
    if let sheets {
      sheets.ask("deleteAccount", AlertCatalogue.deleteAccount(email: profile.email, activeDownloads: downloads,
                                                               delete: { deleteAccount(account) }, cancel: {}))
      return
    }
    modals.present(.sensitiveOperation(AlertCatalogue.deleteAccount(email: profile.email, activeDownloads: downloads, delete: {
      modals.present(.accountPreferences(.account))
      deleteAccount(account)
    }, cancel: { modals.present(.accountPreferences(.account)) })))
  }

  private func deleteAccount(_ account: DewAccount) {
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

  // MARK: Signed out

  /// Signed out: the one sign-in in Settings (Dew Agent points here); Sync's choices and backups follow it.
  private func signedOut(_ account: DewAccount) -> some View {
    SettingsGroup(footer: account.signedOutReason) {
      SettingsRow("Sign in to Dew", subtitle: "Sync your workspaces and pages across your Macs, and use Dew Agent. Your pages on this Mac stay as they are.") {
        // Over Settings, which stays on Account (2026-11-18); without the sheet layer, the card replaces it.
        SettingsButton("Sign in", prominent: true, id: "account.signIn") {
          if let sheets { sheets.signIn() } else { env.modals.present(.signIn) }
        }
          .e2eFrame("account.signIn")
      }
    }
  }
}

/// The user's picture, or the first letter of their name in a circle tinted by their email's hash, either `size` across.
public struct AccountAvatar: View {
  let profile: DewAccount.Profile
  let size: CGFloat

  public init(profile: DewAccount.Profile, size: CGFloat) {
    self.profile = profile
    self.size = size
  }

  /// One of nine tag colours, picked by `strHash(email) % 9`.
  static func tint(for email: String) -> Color {
    let names = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "quick"]
    switch names[abs(DewAccount.Profile.strHash(email) % names.count)] {
    case "red": return .brandRed
    case "orange": return .brandOrange
    case "yellow": return Swatch.yellow
    case "green": return Swatch.green
    case "teal": return Swatch.teal
    case "purple": return .brandPurple
    case "pink": return Swatch.pink
    case "quick": return .primary
    default: return Swatch.blue.highlighted(.low)
    }
  }

  private var letter: some View {
    Image(systemName: profile.initialSymbol)
      .font(.system(size: size))
      .foregroundColor(Self.tint(for: profile.email))
      .frame(width: size, height: size)
  }

  public var body: some View {
    if let url = profile.profileURL {
      AsyncImage(url: url) { phase in
        if let image = phase.image {
          image.resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
        } else {
          letter
        }
      }
      .frame(width: size, height: size)
    } else {
      letter
    }
  }
}

/// A row: a small grey title, optional italic note on the right, the value (when `copyable`: a grey rounded field
/// with a clipboard icon that copies the value when clicked).
public struct AccountInfoRow: View {
  let title: String
  let text: String
  var subText: String?
  var copyable = false
  var alert = false
  /// Only the value (no title row), for Settings › Account's profile row.
  var compact = false
  @State private var copied = false
  @State private var hovered = false

  public init(title: String, text: String, subText: String? = nil, copyable: Bool = false, alert: Bool = false, compact: Bool = false) {
    self.title = title
    self.text = text
    self.subText = subText
    self.copyable = copyable
    self.alert = alert
    self.compact = compact
  }

  public var body: some View {
    if compact { copyField } else { full }
  }

  private var full: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .font(.system(.subheadline, design: .rounded))
          .foregroundColor(.secondary.opacity(0.6))
          .padding(.horizontal, 5)
        Spacer()
        if let subText {
          Text(subText).font(.subheadline).italic().foregroundColor(.secondary.opacity(0.4))
        }
      }
      if copyable {
        copyField
      } else {
        HStack(spacing: 5) {
          if alert {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.alert)
          }
          Text(text)
            .foregroundColor(alert ? .alert : .primary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 5)
      }
    }
  }

  /// Compact and too long for its line (Account's email beside the member card): the name before "@" ends in "…" and
  /// "@domain" stays whole, so it still reads as your address (Copy copies all of it).
  @ViewBuilder private var valueText: some View {
    if compact, let at = text.lastIndex(of: "@"), at != text.startIndex {
      HStack(spacing: 0) {
        Text(verbatim: String(text[..<at])).lineLimit(1).truncationMode(.tail)
        // Shortened last, but still able to (a very long domain).
        Text(verbatim: String(text[at...])).lineLimit(1).truncationMode(.tail).layoutPriority(1)
      }
    } else {
      Text(text)
    }
  }

  private var copyField: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    } label: {
      HStack(spacing: 5) {
        valueText
          .font(compact ? SettingsMetrics.subtitleFont : .system(.body, design: .rounded))
          .foregroundColor(compact ? SettingsMetrics.secondaryText : .primary.opacity(0.8))
        if !compact || hovered || copied {
          // Compact (Account's line): no spacer, so hovering never widens the field past its icon.
          if !compact { Spacer(minLength: 0) }
          Image(systemName: copied ? "checkmark" : hovered ? "clipboard.fill" : "clipboard")
            .font(compact ? .system(size: 10, weight: .medium) : .body.weight(.medium))
            .foregroundColor(.secondary)
            .opacity(hovered ? 0.4 : 0.2)
        }
      }
      .padding(.horizontal, compact ? 0 : 5)
      .padding(.vertical, compact ? 0 : 5)
      .background(Color.secondary.opacity(hovered ? 0.1 : compact ? 0 : 0.05))
      .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .dewPointerStyle(.link)
    .dewToolTip("Copy")
    .accessibilityLabel("Copy \(text)")
    .animationWrapper(.fastSnap, value: hovered)
  }
}

/// A view behind a SwiftUI button that AppKit can open a menu from (the share menu needs a real view to point at).
struct ShareAnchor: NSViewRepresentable {
  final class Box { weak var view: NSView? }
  let box: Box

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { box.view = view }
}
