import Foundation

/// Profiles (2026-10-23; `BrowserProfile`): made, renamed, recoloured, made the default and deleted in
/// Preferences › Profiles; a workspace is put on one there and in its settings popover (`setProfile(_:for:)`).
extension BrowserActions {
  /// A new profile, signed in nowhere yet, with the next free colour. A name another profile has gets a number.
  @discardableResult
  public func createProfile(name: String, color: ProfileColor? = nil) -> BrowserProfile {
    makeProfile(name: name, color: color, id: UUID())
  }

  /// "New Profile…" in a workspace's settings: a profile named after the workspace, which moves to it. It has the
  /// workspace's id when no profile does, so a workspace that had Separate Profiles turned off finds the logins and applets
  /// it had then.
  @discardableResult
  public func createProfile(for ws: Workspace) -> BrowserProfile {
    let id = library.profile(withID: ws.id) == nil ? ws.id : UUID()
    let title = ws.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let profile = makeProfile(name: title.isEmpty ? "Profile" : title, color: nil, id: id)
    setProfile(profile.id, for: ws)
    return profile
  }

  private func makeProfile(name: String, color: ProfileColor?, id: UUID) -> BrowserProfile {
    let profile = BrowserProfile(id: id, name: BrowserProfile.uniqueName(name, avoiding: library.profiles.map(\.name)),
                                 color: color ?? ProfileColor.next(after: library.profiles.map(\.color)))
    library.addProfile(profile)
    return profile
  }

  /// An empty name keeps the old one; a name another profile has gets a number.
  public func renameProfile(_ id: UUID, to name: String) {
    guard var profile = library.profile(withID: id) else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != profile.name else { return }
    profile.name = BrowserProfile.uniqueName(trimmed, avoiding: library.profiles.filter { $0.id != id }.map(\.name))
    library.updateProfile(profile)
  }

  public func setProfileColor(_ id: UUID, to color: ProfileColor) {
    guard var profile = library.profile(withID: id), profile.color != color else { return }
    profile.color = color
    library.updateProfile(profile)
  }

  /// The profile new workspaces get. Existing workspaces stay where they are.
  public func setDefaultProfile(_ id: UUID) {
    guard library.profile(withID: id) != nil else { return }
    library.defaultProfileID = id
  }

  /// Where a deleted profile's workspaces and applets go: the default profile, Personal when it's the one deleted.
  public func profileTakingOver(from id: UUID) -> BrowserProfile {
    library.defaultProfileID == id ? library.personalProfile : library.defaultProfile
  }

  /// Deletes a profile (never Personal; Preferences › Profiles asks first, it can't be undone). Its workspaces, open and
  /// archived (and incognito ones, whose profile it was for later), move to `profileTakingOver(from:)`, their open pages
  /// with them, and so do its applets, as many as that set has room for. Then its cookies and site data are deleted.
  public func deleteProfile(_ id: UUID) {
    guard id != BrowserProfile.personalID, let profile = library.profile(withID: id) else { return }
    let target = profileTakingOver(from: id)
    for ws in library.workspaces(onProfile: id) { setProfile(target.id, for: ws) }
    let targetScope = AppletScope(profileID: target.id)
    for tab in library.applets(in: .profile(id)) {
      if library.activeApplet === tab { leaveApplet() }
      fx.unload(tab)
      library.removeApplet(tab)
      if library.applets(in: targetScope).count < BrowserLibrary.maxApplets { library.insertApplet(tab, in: targetScope) }
    }
    library.removeProfile(id)
    fx.deleteProfileData(profile.engineProfile)
  }
}
