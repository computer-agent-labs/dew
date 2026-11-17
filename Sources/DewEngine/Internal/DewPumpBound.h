// When the message pump's timer fires (DewMessagePump.mm, DewPumpTimer.h): the bound between turns. Header-only, so the
// engine's unit tests run it without the framework (Tests/DewEngineTests/PumpBoundTests.mm).
//
// Two deadlines share the pump's one timer, which fires at the earlier of them:
// - Chromium's own: the delay it asked for (OnScheduleMessagePumpWork with a positive delay), kept exactly. Only a new
//   positive delay from Chromium replaces it; nothing of the pump's moves it later.
// - The fallback (the watchdog), armed after every turn: the 33 ms busy bound while input, a shell motion, a load, a
//   dew command or a link from another app happened in the last 2 s, or the last turn used its whole slice (a backlog
//   Chromium won't ask for again); otherwise the rest bound. It is armed next to Chromium's deadline, never over
//   it, and an armed fallback only moves earlier, except after a turn that serviced Chromium's deadline: that turn
//   sets it afresh from its own end (as the old bound let Chromium's delay replace the watchdog), so Chromium's
//   frequent delays don't bring an extra empty turn every 33 ms. Every turn is still followed by another within the
//   bound.
// The rest bound is 33 ms by default, so the pump still wakes 30 times a second at rest. 250 ms is opt-in
// (DEW_PUMP_BOUND_REST=1), until the release engine carries CEF patch 0022: stock CEF's MessagePumpExternal drops the
// next delayed run time DoWork returns, so delayed work Chromium posts during a turn is only picked up by the fallback.
// At 250 ms such a task can wait up to 250 ms at rest instead of 33 ms.
// Immediate work (a delay of 0 or less) never goes through the timer: it signals the pump's source at once.
// DEW_PUMP_BOUND_OLD=1 keeps the old fixed 33 ms bound (DewMessagePump.mm's own path; nothing here is used then).
#pragma once

#include <algorithm>
#include <cstdint>
#include <limits>

namespace dew {

constexpr int64_t kPumpBusyBoundMs = 1000 / 30;  // 33, cefclient's bound and the only one before this
constexpr int64_t kPumpIdleBoundMs = 250;  // the rest bound with DEW_PUMP_BOUND_REST=1 (opt-in)
constexpr double kPumpBusyWindowMs = 2000;  // input, motion or a load this recently keeps the busy bound (a hypothesis)
constexpr double kPumpNoDeadline = std::numeric_limits<double>::infinity();
// The timer counts as firing for a deadline this close (the run loop's clock and the pump's clock are read apart).
constexpr double kPumpTimerSlackMs = 0.5;

// Absolute times on the pump's clock (ms); kPumpNoDeadline for none.
struct PumpDeadlines {
  double chromium = kPumpNoDeadline;
  double fallback = kPumpNoDeadline;
};

// Immediate ScheduleWork wakes the pump at once (its source), never through the timer.
inline bool PumpWakesAtOnce(int64_t delay_ms) {
  return delay_ms <= 0;
}

// Busy: activity in the last 2 s, or the last turn used its whole slice.
inline bool PumpIsBusy(double since_activity_ms, bool last_full) {
  return last_full || since_activity_ms < kPumpBusyWindowMs;
}

// The rest bound for DEW_PUMP_BOUND_REST's value: 250 ms for "1", else 33 ms (the default).
inline int64_t PumpRestBoundMs(const char* rest_env) {
  return rest_env && rest_env[0] == '1' && rest_env[1] == '\0' ? kPumpIdleBoundMs : kPumpBusyBoundMs;
}

// The environment variable that opts into the 250 ms rest bound (read by PumpTimer::InstallForPump).
constexpr const char* kPumpRestBoundEnv = "DEW_PUMP_BOUND_REST";

// The fallback bound after a turn: 33 ms while busy, else the rest bound.
inline int64_t PumpFallbackBoundMs(double since_activity_ms, bool last_full, int64_t rest_bound_ms) {
  return PumpIsBusy(since_activity_ms, last_full) ? kPumpBusyBoundMs : rest_bound_ms;
}

// Chromium asked for its work in `delay_ms` (> 0): its deadline, replacing its own earlier one; the fallback is untouched.
inline void PumpArmChromium(PumpDeadlines& d, double now_ms, int64_t delay_ms) {
  d.chromium = now_ms + static_cast<double>(delay_ms);
}

// A turn ended at `now_ms`: the fallback is armed (or moved earlier, never later), or, after a turn that serviced
// Chromium's deadline, set afresh from its end; Chromium's deadline is untouched.
inline void PumpArmFallback(PumpDeadlines& d, double now_ms, double since_activity_ms, bool last_full,
                            bool serviced_chromium, int64_t rest_bound_ms) {
  const double at = now_ms + static_cast<double>(PumpFallbackBoundMs(since_activity_ms, last_full, rest_bound_ms));
  d.fallback = serviced_chromium ? at : std::min(d.fallback, at);
}

// A turn starting at `now_ms` services Chromium's deadline if it has come: true, and it is cleared. Before it, even by
// less than the timer's slack, it stays (Chromium won't ask again; the timer fires again for it).
inline bool PumpTakeDueChromium(PumpDeadlines& d, double now_ms) {
  if (d.chromium > now_ms) {
    return false;
  }
  d.chromium = kPumpNoDeadline;
  return true;
}

// The timer fired at `now_ms`: clears a fallback that has come; true if Chromium's deadline has (the wake is Chromium's).
inline bool PumpTimerFiredForChromium(PumpDeadlines& d, double now_ms) {
  if (d.fallback <= now_ms + kPumpTimerSlackMs) {
    d.fallback = kPumpNoDeadline;
  }
  return d.chromium <= now_ms + kPumpTimerSlackMs;
}

// The timer's delay from `now_ms`: the earlier deadline, never later than Chromium's, 0 for one already passed;
// kPumpNoDeadline when neither is armed (the timer is left as it is).
inline double PumpTimerDelayMs(const PumpDeadlines& d, double now_ms) {
  const double at = std::min(d.chromium, d.fallback);
  if (at == kPumpNoDeadline) {
    return kPumpNoDeadline;
  }
  return std::max(0.0, at - now_ms);
}

// A watchdog (fallback) turn, by what it found (pumpStats `watchdogTurns`).
enum PumpWatchdogTurn : int {
  kPumpWatchdogEmpty = 0,         // found nothing to do
  kPumpWatchdogDeadline,          // serviced an explicit Chromium deadline that had come
  kPumpWatchdogContinuation,      // went on after a turn that used its whole slice
  kPumpWatchdogUnexplained,       // found work with neither: a possible missed wake, to investigate. A lower bound:
                                  // a missed wake that another wake (the source, input) serviced first isn't counted
  kPumpWatchdogTurnCount,
};

inline PumpWatchdogTurn PumpClassifyWatchdogTurn(bool found_work, bool serviced_deadline, bool after_full) {
  if (!found_work) {
    return kPumpWatchdogEmpty;
  }
  if (serviced_deadline) {
    return kPumpWatchdogDeadline;
  }
  return after_full ? kPumpWatchdogContinuation : kPumpWatchdogUnexplained;
}

}  // namespace dew
