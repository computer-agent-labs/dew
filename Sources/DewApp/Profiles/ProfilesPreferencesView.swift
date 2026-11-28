import DewCore
import SwiftUI

/// Preferences › Profiles (2026-10-23): the profiles (`BrowserProfile`) with their colour, name, workspaces and
/// menu (rename, colour, use for new workspaces, delete), "New Profile" and every workspace with the profile it's on.
/// The sites that always opened in a profile became rules for its workspace (Preferences › External links, 2026-10-29).
/// Like Safari's, Personal is built in (it can be renamed, not deleted); like Firefox's containers, a profile keeps
/// cookies and sign-ins apart while history and saved passwords are the same everywhere (the note at the bottom).
struct ProfilesPreferencesView: View {
  let app: AppState
  let env: CommandEnvironment
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @Environment(\.settingsSheets) private var sheets
  @State private var renaming: UUID?
  @State private var draftName = ""
  @FocusState private var nameFieldFocused: Bool

  private var library: BrowserLibrary { app.library }
  private var actions: BrowserActions { app.actions }

  /// The workspaces a profile can be picked for (`BrowserLibrary.profileListedWorkspaces`).
  private var assignableWorkspaces: [Workspace] { library.profileListedWorkspaces }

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
    // What the Workspaces list shows for it.
    let workspaces = library.profileListedWorkspaces(onProfile: profile.id)
    let isDefault = profile.id == library.defaultProfileID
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
          // Pointer action: profile-double-click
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
          WorkspaceIconOrGlyph(workspace: ws, glyphSize: 12 * 4 / 3) {
            SidebarIconView(icon: ws.workspaceIcon, font: .system(size: 12), size: 18, imageCornerRadius: 4)
          }
            .frame(width: 22, height: 22)
            .dewToolTip(ws.displayTitle)
        }
      }
      profileMenu(profile, isDefault: isDefault)
    }
    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    .padding(.vertical, 8)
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
      .dewToolTip("New workspaces start in this profile")
  }

  private func workspaceSummary(_ workspaces: [Workspace], profile: BrowserProfile) -> String {
    let applets = library.applets(in: AppletScope(profileID: profile.id)).count
    var parts = [workspaces.isEmpty ? "No workspaces" : "\(workspaces.count) \("workspace".pluralize(count: workspaces.count))"]
    if applets > 0 { parts.append("\(applets) \("pinned page".pluralize(count: applets))") }
    return parts.joined(separator: " · ")
  }

  private func profileMenuItems(_ profile: BrowserProfile, isDefault: Bool) -> [DewMenuItem] {
    var items: [DewMenuItem] = [
      .button("Rename") { startRenaming(profile) },
      .menu("Color", ProfileColor.allCases.map { color in
        .button(color.title, checked: color == profile.color) { actions.setProfileColor(profile.id, to: color) }
      }),
      .button(isDefault ? "Default for New Workspaces" : "Use for New Workspaces", checked: isDefault, enabled: !isDefault) {
        actions.setDefaultProfile(profile.id)
      },
    ]
    if !profile.isPersonal {
      items += [.divider, .button("Delete Profile…", role: .destructive) { confirmDelete(profile) }]
    }
    return items
  }

  private func profileMenu(_ profile: BrowserProfile, isDefault: Bool) -> some View {
    let items = profileMenuItems(profile, isDefault: isDefault)
    return Menu {
      DewMenuContent(items)
    } label: {
      Image(systemName: "ellipsis.circle.fill").font(.system(size: 17, weight: .semibold)).foregroundColor(.secondary)
    }
    .accessibilityLabel("\(profile.name) options")
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.basic)
    .frame(width: 22, height: 22)
    .opensMenu(items)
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
      WorkspaceIconOrGlyph(workspace: ws, glyphSize: 13 * 4 / 3) {
        SidebarIconView(icon: ws.workspaceIcon, font: .system(size: 13), size: 18, imageCornerRadius: 4)
      }
        .frame(width: 20, height: 20)
      Text(ws.displayTitle).lineLimit(1)
      Spacer(minLength: 8)
      ProfilePickerMenu(app: app, workspace: ws)
    }
    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    .padding(.vertical, 6)
    .e2eFrame("preferences.profiles.workspace.\(ws.displayTitle)")
  }

  // MARK: What a profile keeps apart

  private var separationNote: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("Separate in each profile: cookies and sign-ins, site data, pinned pages, and what extensions are signed in to.",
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

  private func newProfile() {
    let profile = actions.createProfile(name: "New Profile")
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
    let applets = library.applets(in: .profile(profile.id)).isEmpty ? "" : "Its pinned pages go there too, as many as fit. "
    let id = profile.id
    let modals = env.modals
    let actions = self.actions
    let title = "Delete “\(profile.name)”?"
    let message = "\(moves)\(applets)You'll be signed out of every site you signed in to in this profile, and its cookies and site data are deleted. This can't be undone."
    // Over Settings, which stays on Profiles (it closed, and both buttons opened it again).
    if let sheets {
      sheets.ask("deleteProfile", SensitiveOperation(title: title, message: message, icon: .symbol("person.crop.circle.badge.xmark"), buttons: [
        ModalButton(title: "Delete Profile", style: .mildDanger, shortcutEnabled: false) { actions.deleteProfile(id) },
        ModalButton(title: "Cancel", style: .cancelAction) {},
      ]))
      return
    }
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

/// A workspace's profile as a menu (Preferences › Profiles, the workspace settings popover): its badge and name; the
/// profiles to move it to, "New Profile…" (one named after it, `BrowserActions.createProfile(for:)`) and, from the
/// popover, "Manage Profiles…".
struct ProfilePickerMenu: View {
  let app: AppState
  let workspace: Workspace
  var manageProfiles: (() -> Void)?

  private func menuItems(current: BrowserProfile) -> [DewMenuItem] {
    var items: [DewMenuItem] = app.library.profiles.map { profile in
      .button(profile.name, checked: profile.id == current.id) { app.actions.setProfile(profile.id, for: workspace) }
    }
    items += [.divider, .button("New Profile…") { app.actions.createProfile(for: workspace) }]
    if let manageProfiles { items.append(.button("Manage Profiles…") { manageProfiles() }) }
    return items
  }

  var body: some View {
    let current = app.library.profile(of: workspace)
    let items = menuItems(current: current)
    Menu {
      DewMenuContent(items)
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
    .opensMenu(items)
    .accessibilityIdentifier("profilePicker.\(workspace.id.uuidString)")
    .e2eFrame("profilePicker.\(workspace.id.uuidString)")
  }
}
