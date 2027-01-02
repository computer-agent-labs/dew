#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import DewCore
import Foundation

/// Tests' shorthands over the model's per-profile calls (`setOn`, `setPinned`, `isOn`).
extension ExtensionsModel {
  /// The profiles an extension is on in, in the list's order.
  func onProfiles(_ id: String) -> [UUID] { profileIDs.filter { isOn(id, inProfile: $0) } }

  /// On in every profile.
  func isOnEverywhere(_ id: String) -> Bool { profileIDs.allSatisfy { isOn(id, inProfile: $0) } }

  /// On (or off) in every profile.
  func setOnEverywhere(_ id: String, _ on: Bool) { setOn(id, on, inProfiles: profileIDs) }

  /// On in the profile a workspace shows (`profile(of:)`), pinned there if it was, and off in every other.
  func setOnOnly(_ id: String, inProfileOf workspace: UUID?) {
    let home = profile(of: workspace)
    setOn(id, true, inProfiles: [home])
    setOn(id, false, inProfiles: profileIDs.filter { $0 != home })
  }

  /// A profile's state set as it is (a test putting back what it changed).
  func setState(_ id: String, inProfile profile: UUID, _ state: ExtensionProfileState) {
    switch state {
    case .off: setOn(id, false, inProfiles: [profile])
    case .on:
      setOn(id, true, inProfiles: [profile])
      setPinned(id, inProfile: profile, pinned: false)
    case .pinned: setPinned(id, inProfile: profile, pinned: true)
    }
  }
}
