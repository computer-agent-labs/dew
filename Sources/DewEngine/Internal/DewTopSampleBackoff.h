// The top-colour sampler's backoff while a page's top keeps changing (DewBrowser). Header-only
// so the engine's unit tests run it without the framework.
#pragma once

#include <algorithm>

namespace dew {

// While a page's top keeps changing (topChurning), each capture that changes nothing shown doubles the wait before the
// next, from the usual second up to this; a capture that changes something, a new run of changes or a new document
// starts again at a second. A whole-page capture costs about 0.47 W on a page whose top moves all the time, most of it
// spent re-measuring a colour that hasn't changed; the band then follows such a top's colour change up to this many
// seconds late instead of one: a deliberate trade for the power saved.
constexpr double kTopSampleChurnBackoffMax = 8;

// The wait before the next capture, after one: changed nothing shown while the top still churns → doubled (from a
// second, at most kTopSampleChurnBackoffMax); changed something, or the top is still → a second. A capture thrown out
// for its geometry (not accepted) that changed nothing leaves the wait as it was.
inline double NextTopChurnInterval(double current, bool accepted, bool shownChanged, bool churning) {
  if (!accepted && !shownChanged) {
    return current;
  }
  if (!shownChanged && churning) {
    return std::min(kTopSampleChurnBackoffMax, std::max(1.0, current) * 2);
  }
  return 1.0;
}

}  // namespace dew
