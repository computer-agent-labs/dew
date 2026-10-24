import DewCore
import SwiftUI

/// Preferences › Profiles (2026-10-23): the profiles (`BrowserProfile`) with their colour, name, workspaces and
/// menu (rename, colour, use for new workspaces, add a site, delete), "New Profile", every workspace with the profile it's
/// on, and the sites that always open in the selected profile (2026-10-24; a click on a profile selects it).
/// Like Safari's, Personal is built in (it can be renamed, not deleted); like Firefox's containers, a profile keeps
/// cookies and sign-ins apart while history and saved passwords are the same everywhere (the note at the bottom).
struct ProfilesPreferencesView: View {
  let app: AppState
  let env: CommandEnvironment
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var renaming: UUID?
  @State private var draftName = ""
  @FocusState private var nameFieldFocused: Bool
  @State private var selectedID: UUID?
  @State private var siteDraft = ""
  @State private var siteMessage: String?
  @FocusState private var siteFieldFocused: Bool

  private var library: BrowserLibrary { app.library }
  private var actions: BrowserActions { app.actions }

  /// The workspaces a profile can be picked for: incognito pages never use one, "Shared with me" and a quick
  /// workspace's "+" placeholder aren't the user's to sort.
  /// The profile whose sites show: the one clicked last, else the default.
  private var selectedProfile: BrowserProfile { library.profile(withID: selectedID) ?? library.defaultProfile }

  private var assignableWorkspaces: [Workspace] {
    library.workspaces.filter { !$0.isPrivate && !$0.isSpecial }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Each profile has its own cookies and sign-ins. Workspaces on the same profile share them, so workspaces on two profiles can be signed in to two accounts of the same site.")
        .font(SettingsMetrics.subtitleFont)
        .foregroundColor(SettingsMetrics.secondaryText)
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .fixedSize(horizontal: false, vertical: true)
      HStack(alignment: .top, spacing: 24) {
        profilesColumn.frame(width: 390)
        workspacesColumn.frame(maxWidth: .infinity)
      }
      sitesSection
      separationNote
    }
    .padding(.top, 4)
    .padding(.bottom, 16)
    .onChange(of: nameFieldFocused) { _, focused in if !focused { commitRename() } }
  }

  // MARK: Profiles

  private var profilesColumn: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Profiles").font(SettingsMetrics.groupLabelFont).foregroundColor(SettingsMetrics.secondaryText)
          .padding(.leading, SettingsMetrics.rowHorizontalPadding)
        Spacer()
        Button(action: newProfile) {
          HStack(spacing: 4) {
            Image(systemName: "plus")
            Text("New Profile")
          }
          .font(SettingsMetrics.titleFont)
          .padding(.horizontal, 3)
        }
        .buttonStyle(.simple(.secondary, slim: true))
        .accessibilityIdentifier("preferences.profiles.new")
        .e2eFrame("preferences.profiles.new")
      }
      // One card, like every group in Settings.
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(library.profiles.enumerated()), id: \.element.id) { index, profile in
            if index > 0 { SettingsHairline() }
            profileRow(profile)
          }
        }
      }
      .frame(height: 180, alignment: .top)
      .settingsCard()
    }
  }

  private func profileRow(_ profile: BrowserProfile) -> some View {
    let workspaces = library.workspaces(onProfile: profile.id).filter { !$0.isPrivate }
    let isDefault = profile.id == library.defaultProfileID
    let isSelected = profile.id == selectedProfile.id
    return HStack(spacing: 10) {
      ProfileBadge(profile: profile, size: 26)
      VStack(alignment: .leading, spacing: 2) {
        if renaming == profile.id {
          TextField("Profile name", text: $draftName)
            .textFieldStyle(.plain)
            .fontWeight(.medium)
            .focused($nameFieldFocused)
            .onSubmit(commitRename)
            .onExitCommand { renaming = nil }
            .accessibilityIdentifier("preferences.profiles.name")
        } else {
          HStack(spacing: 6) {
            Text(profile.name).fontWeight(.medium).lineLimit(1)
            if isDefault { defaultChip }
          }
          .onTapGesture(count: 2) { startRenaming(profile) }
        }
        Text(workspaceSummary(workspaces, profile: profile))
          .font(.caption)
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      HStack(spacing: -4) {
        ForEach(workspaces.prefix(4)) { ws in
          SidebarIconView(icon: ws.workspaceIcon, font: .system(size: 12), size: 18, imageCornerRadius: 4)
            .frame(width: 22, height: 22)
            .help(ws.displayTitle)
        }
      }
      profileMenu(profile, isDefault: isDefault)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(theme.background.highlighted(.low))
    .smoothCornerRadius(8)
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.accent, lineWidth: 1.5).opacity(isSelected ? 1 : 0))
    .contentShape(Rectangle())
    .onTapGesture { select(profile) }
    .e2eFrame("preferences.profiles.row.\(profile.name)")
  }

  private var defaultChip: some View {
    Text("Default")
      .font(.caption.weight(.medium))
      .foregroundColor(theme.accent)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(theme.accent.opacity(0.15))
      .clipShape(Capsule())
      .help("New workspaces start in this profile.")
  }

  private func workspaceSummary(_ workspaces: [Workspace], profile: BrowserProfile) -> String {
    let applets = library.applets(in: AppletScope(profileID: profile.id)).count
    var parts = [workspaces.isEmpty ? "No workspaces" : "\(workspaces.count) \("workspace".pluralize(count: workspaces.count))"]
    if applets > 0 { parts.append("\(applets) \("applet".pluralize(count: applets))") }
    if !profile.sites.isEmpty { parts.append("\(profile.sites.count) \("site".pluralize(count: profile.sites.count))") }
    return parts.joined(separator: " · ")
  }

  private func profileMenu(_ profile: BrowserProfile, isDefault: Bool) -> some View {
    Menu {
      Button("Rename") { startRenaming(profile) }
      Menu("Color") {
        ForEach(ProfileColor.allCases, id: \.self) { color in
          Button { actions.setProfileColor(profile.id, to: color) } label: {
            if color == profile.color { Label(color.title, systemImage: "checkmark") } else { Text(color.title) }
          }
        }
      }
      Button("Add a Site…") {
        select(profile)
        Task { @MainActor in siteFieldFocused = true }
      }
      Button { actions.setDefaultProfile(profile.id) } label: {
        if isDefault { Label("Default for New Workspaces", systemImage: "checkmark") } else { Text("Use for New Workspaces") }
      }
      .disabled(isDefault)
      if !profile.isPersonal {
        Divider()
        Button("Delete Profile…", role: .destructive) { confirmDelete(profile) }
      }
    } label: {
      Image(systemName: "ellipsis.circle.fill").font(.system(size: 17, weight: .semibold)).foregroundColor(.secondary)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.basic)
    .frame(width: 22, height: 22)
    .accessibilityIdentifier("preferences.profiles.menu.\(profile.name)")
    .e2eFrame("preferences.profiles.menu.\(profile.name)")
  }

  // MARK: Workspaces

  private var workspacesColumn: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Workspaces").font(SettingsMetrics.groupLabelFont).foregroundColor(SettingsMetrics.secondaryText)
        .padding(.leading, SettingsMetrics.rowHorizontalPadding)
        .frame(height: 22)
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(assignableWorkspaces.enumerated()), id: \.element.id) { index, ws in
            if index > 0 { SettingsHairline() }
            workspaceRow(ws)
          }
        }
      }
      .frame(height: 180, alignment: .top)
      .settingsCard()
    }
  }

  private func workspaceRow(_ ws: Workspace) -> some View {
    HStack(spacing: 8) {
      SidebarIconView(icon: ws.workspaceIcon, font: .system(size: 13), size: 18, imageCornerRadius: 4)
        .frame(width: 20, height: 20)
      Text(ws.displayTitle).lineLimit(1)
      Spacer(minLength: 8)
      ProfilePickerMenu(app: app, workspace: ws)
    }
    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    .padding(.vertical, 6)
    .e2eFrame("preferences.profiles.workspace.\(ws.displayTitle)")
  }

  // MARK: Sites that always open in the selected profile

  private var sitesSection: some View {
    let profile = selectedProfile
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Text("Always open in").font(.title3).fontWeight(.medium)
        ProfileBadge(profile: profile, size: 18)
        Text(profile.name).font(.title3).fontWeight(.medium).lineLimit(1)
      }
      .e2eFrame("preferences.profiles.sites.\(profile.name)")
      Text("Links to these sites from other apps, and pages for them opened from the command bar, open in a workspace on this profile.")
        .font(.callout)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      SiteChipsLayout(spacing: 6) {
        ForEach(profile.sites, id: \.self) { site in siteChip(site, in: profile) }
        TextField("Add a site, like github.com", text: $siteDraft)
          .textFieldStyle(.plain)
          .focused($siteFieldFocused)
          .onSubmit { addSite(to: profile) }
          .frame(width: 210)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(theme.background.highlighted(.low))
          .smoothCornerRadius(6)
          .accessibilityIdentifier("preferences.profiles.sites.field")
          .e2eFrame("preferences.profiles.sites.field")
      }
      if let siteMessage {
        Text(siteMessage).font(.caption).foregroundColor(.secondary)
      }
    }
  }

  private func siteChip(_ site: String, in profile: BrowserProfile) -> some View {
    HStack(spacing: 4) {
      Text(site).lineLimit(1)
      Button { actions.removeSite(site, from: profile.id) } label: {
        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(.secondary)
      }
      .buttonStyle(.basic)
      .help("Remove \(site)")
      .accessibilityIdentifier("preferences.profiles.site.remove.\(site)")
      .e2eFrame("preferences.profiles.site.remove.\(site)")
    }
    .padding(.leading, 8)
    .padding(.trailing, 6)
    .padding(.vertical, 4)
    .background(profile.color.color.opacity(0.18))
    .clipShape(Capsule())
    .e2eFrame("preferences.profiles.site.\(site)")
  }

  // MARK: What a profile keeps apart

  private var separationNote: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("Separate in each profile: cookies and sign-ins, site data, applets, and what extensions are signed in to.",
            systemImage: "person.2.circle")
      Label("The same in every profile: history, saved passwords, and the extensions you install.",
            systemImage: "square.on.square")
    }
    .font(SettingsMetrics.subtitleFont)
    .foregroundColor(SettingsMetrics.secondaryText)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
  }

  // MARK: Actions

  private func select(_ profile: BrowserProfile) {
    guard profile.id != selectedProfile.id else { return }
    selectedID = profile.id
    siteDraft = ""
    siteMessage = nil
  }

  /// A typed site joins the profile's (and leaves another's: a site opens in one profile).
  private func addSite(to profile: BrowserProfile) {
    let typed = siteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty else { return }
    guard let site = BrowserProfile.site(from: typed) else {
      siteMessage = "“\(typed)” isn't a site address, like github.com."
      return
    }
    let previous = library.profiles.first { $0.id != profile.id && $0.sites.contains(site) }
    actions.addSite(site, to: profile.id)
    siteDraft = ""
    siteMessage = previous.map { "\(site) moved here from \($0.name)." }
  }

  private func newProfile() {
    let profile = actions.createProfile(name: "New Profile")
    select(profile)
    startRenaming(profile)
  }

  private func startRenaming(_ profile: BrowserProfile) {
    commitRename()
    draftName = profile.name
    renaming = profile.id
    // The field exists from the next update on.
    Task { @MainActor in nameFieldFocused = true }
  }

  private func commitRename() {
    guard let id = renaming else { return }
    renaming = nil
    actions.renameProfile(id, to: draftName)
  }

  /// Deleting can't be undone: the dialog says where its workspaces go and that its sign-ins are lost, then Preferences
  /// comes back.
  private func confirmDelete(_ profile: BrowserProfile) {
    let target = actions.profileTakingOver(from: profile.id)
    let count = library.workspaces(onProfile: profile.id).filter { !$0.isPrivate }.count
    let moves = count == 0 ? "" : "Its \(count) \("workspace".pluralize(count: count)) \(count == 1 ? "moves" : "move") to **\(target.name)**. "
    let applets = library.applets(in: .profile(profile.id)).isEmpty ? "" : "Its applets go there too, as many as fit. "
    let id = profile.id
    let modals = env.modals
    let actions = self.actions
    env.modals.present(.modalAlert(ModalContent(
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
}

/// Chips left to right, wrapping onto the next line when the row is full.
private struct SiteChipsLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for i in row.indices {
        let size = subviews[i].sizeThatFits(.unspecified)
        subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
    }
  }

  private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows: [Row] = []
    var row = Row()
    for (i, subview) in subviews.enumerated() {
      let size = subview.sizeThatFits(.unspecified)
      if !row.indices.isEmpty, row.width + spacing + size.width > width {
        let y = row.y + row.height + spacing
        rows.append(row)
        row = Row(y: y)
      }
      row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
      row.height = max(row.height, size.height)
      row.indices.append(i)
    }
    if !row.indices.isEmpty { rows.append(row) }
    return rows
  }
}

/// A workspace's profile as a menu (Preferences › Profiles, the workspace settings popover): its badge and name; the
/// profiles to move it to, "New Profile…" (one named after it, `BrowserActions.createProfile(for:)`) and, from the
/// popover, "Manage Profiles…".
struct ProfilePickerMenu: View {
  let app: AppState
  let workspace: Workspace
  var manageProfiles: (() -> Void)?

  var body: some View {
    let current = app.library.profile(of: workspace)
    Menu {
      ForEach(app.library.profiles) { profile in
        Button { app.actions.setProfile(profile.id, for: workspace) } label: {
          if profile.id == current.id { Label(profile.name, systemImage: "checkmark") } else { Text(profile.name) }
        }
      }
      Divider()
      Button("New Profile…") { app.actions.createProfile(for: workspace) }
      if let manageProfiles { Button("Manage Profiles…", action: manageProfiles) }
    } label: {
      HStack(spacing: 5) {
        ProfileBadge(profile: current, size: 16)
        Text(current.name).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
      }
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.basic)
    .fixedSize()
    .accessibilityIdentifier("profilePicker.\(workspace.id.uuidString)")
    .e2eFrame("profilePicker.\(workspace.id.uuidString)")
  }
}
