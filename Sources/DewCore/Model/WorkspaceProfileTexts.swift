import Foundation

/// What Dew tells the user about workspace profiles (its hints about separate cookies and private workspaces), adapted
/// to what Dew shares. Extensions are installed in
/// every workspace; a separate profile has its own copy of each, so an extension's own sign-in / data is
/// per profile.
public enum WorkspaceProfileTexts {
  /// Workspace settings › "Separate Profiles".
  public static let separateProfilesHint =
    "Login to multiple accounts, if the pages are in different workspaces. Your extensions are installed here too, with their own sign-in."
  /// Workspace settings › "Incognito": every page has its own cookies, deleted when the page closes.
  public static let incognitoHint =
    "History won't be saved, and cookies will be deleted when you close the page: every page has its own. Your extensions run here too."
  /// Extensions manager, under a workspace with Separate Profiles.
  public static let extensionsInSeparateProfile = "This workspace has its own profile: its extensions keep their own sign-in and settings."
}
