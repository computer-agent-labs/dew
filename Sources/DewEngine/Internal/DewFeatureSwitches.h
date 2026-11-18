// Chromium's feature-list switches (--disable-features, --enable-features, --disable-blink-features,
// --enable-blink-features) as Dew adds to them in OnBeforeCommandLineProcessing (DewEngineCore.mm). Header-only so the
// engine's unit tests run it without the framework.
#pragma once

#include <algorithm>
#include <string>
#include <string_view>
#include <vector>

namespace dew {

inline bool IsFeatureListSpace(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v'; }

inline std::string_view TrimFeatureListEntry(std::string_view s) {
  while (!s.empty() && IsFeatureListSpace(s.front())) {
    s.remove_prefix(1);
  }
  while (!s.empty() && IsFeatureListSpace(s.back())) {
    s.remove_suffix(1);
  }
  return s;
}

// The feature one entry of a feature list names: "Name", "Name:param/value", "Name<Trial", "Name<Trial.Group:p/v", and
// "*Name" (Chromium's prefix for a feature tied to a field trial) all name "Name". Spaces around it don't count.
inline std::string FeatureListEntryName(std::string_view entry) {
  entry = TrimFeatureListEntry(entry);
  if (!entry.empty() && entry.front() == '*') {
    entry.remove_prefix(1);
  }
  return std::string(TrimFeatureListEntry(entry.substr(0, entry.find_first_of(":<"))));
}

// CEF writes its own --disable-features before it calls the app's OnBeforeCommandLineProcessing, and
// base::CommandLine keeps only the last value of a repeated switch, so Dew's list must go after CEF's, never in its
// place. The result: `base` (the value already on the command line), then each entry of `added` naming a feature
// neither has named yet, in order. A feature named in both keeps `base`'s entry. Empty entries are dropped; an entry of
// `base` naming a feature in `dropFromBase` is left out (Dew keeps that feature as it was before CEF's list was kept).
inline std::string MergeFeatureList(std::string_view base, std::string_view added,
                                    const std::vector<std::string>& dropFromBase = {}) {
  std::string out;
  std::vector<std::string> names;
  const auto has = [](const std::vector<std::string>& list, const std::string& name) {
    return std::find(list.begin(), list.end(), name) != list.end();
  };
  const auto take = [&](std::string_view list, bool fromBase) {
    size_t start = 0;
    while (true) {
      const size_t comma = list.find(',', start);
      const size_t end = comma == std::string_view::npos ? list.size() : comma;
      const std::string_view entry = TrimFeatureListEntry(list.substr(start, end - start));
      const std::string name = FeatureListEntryName(entry);
      if (!name.empty() && !has(names, name) && !(fromBase && has(dropFromBase, name))) {
        names.push_back(name);
        if (!out.empty()) {
          out += ',';
        }
        out.append(entry);
      }
      if (comma == std::string_view::npos) {
        break;
      }
      start = comma + 1;
    }
  };
  take(base, true);
  take(added, false);
  return out;
}

}  // namespace dew
