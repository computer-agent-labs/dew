#pragma once

#include <string>
#include <unordered_set>

namespace dew {

// CEF 158 frame identifiers are `"<RenderProcessHostID_hex>-<LocalFrameToken>"` (`frame_util::MakeFrameIdentifier`).
// Keying synced scripts by the renderer process ID prefix guarantees exact per-process delivery:
// same-process subframes (including about:blank/srcdoc) skip redundant 105 KB copies, while every distinct renderer
// process (OOPIF or sandboxed iframe) is synced. Call `reset()` on render-process termination so a respawned renderer
// is re-synced even if Chromium reuses the same `RenderProcessHost` ID.
// Returns empty on unexpected formats so callers fall back to sending rather than skipping.
inline std::string ScriptsProcessKey(const std::string& frameId) {
  const size_t dash = frameId.find('-');
  if (dash == std::string::npos || dash == 0) {
    return "";
  }
  return frameId.substr(0, dash);
}

// Tracks which renderer processes of one browser have already received a given user-scripts version.
struct ScriptsSyncState {
  int syncedVersion = -1;
  std::unordered_set<std::string> syncedProcesses;

  void reset() {
    syncedVersion = -1;
    syncedProcesses.clear();
  }

  void noteSynced(const std::string& frameId, int version) {
    if (syncedVersion != version) {
      syncedVersion = version;
      syncedProcesses.clear();
    }
    const std::string key = ScriptsProcessKey(frameId);
    if (!key.empty()) {
      syncedProcesses.insert(key);
    }
  }

  bool needsSync(const std::string& frameId, int version, int versionAtCreate, bool foreignWindow) {
    if (!foreignWindow && versionAtCreate >= 0 && versionAtCreate == version) {
      return false;  // every renderer for this browser already received this exact script list via OnBrowserCreated extra_info
    }
    const std::string key = ScriptsProcessKey(frameId);
    if (!key.empty() && syncedVersion == version && syncedProcesses.count(key) > 0) {
      return false;  // renderer process already received this exact script version
    }
    noteSynced(frameId, version);
    return true;
  }
};

}  // namespace dew
