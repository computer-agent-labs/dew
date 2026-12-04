// The message pump's bound that follows activity (Sources/DewEngine/Internal/DewPumpBound.h, DewPumpTimer.h): the
// policy, a simulated pump driven by it, for each of the bound's invariants, and
// the pump's own timer code on the real main run loop (across threads, in a nested mode, at rest).
#import <XCTest/XCTest.h>

#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <string>
#include <vector>

#include "DewPumpBound.h"
#include "DewPumpTimer.h"

using namespace dew;

namespace {

// A pump on a simulated clock, scheduled only by DewPumpBound.h, as DewMessagePump.mm does with the bound that follows
// activity and (unless `rest_bound` says otherwise) the 250 ms rest bound (DEW_PUMP_BOUND_REST=1): the timer fires at
// PumpTimerDelayMs, each turn takes `turn_ms` and, after it, arms the fallback.
struct SimPump {
  PumpDeadlines d;
  double now = 0;
  double activity = -1e9;  // no activity yet
  bool last_full = false;
  double turn_ms = 0.05;
  int64_t rest_bound = kPumpIdleBoundMs;
  int64_t reask_ms = 0;                // > 0: each turn that services Chromium's deadline asks again for this delay
  std::vector<double> turns;           // when each turn started
  std::vector<double> deadline_turns;  // turns that serviced Chromium's deadline

  void Turn(bool full = false) {
    turns.push_back(now);
    const bool serviced = PumpTakeDueChromium(d, now);
    if (serviced) {
      deadline_turns.push_back(now);
    }
    now += turn_ms;
    if (serviced && reask_ms > 0) {
      PumpArmChromium(d, now, reask_ms);
    }
    last_full = full;
    PumpArmFallback(d, now, now - activity, last_full, serviced, rest_bound);
  }
  void Chromium(int64_t delay_ms) { PumpArmChromium(d, now, delay_ms); }
  // Runs timer-driven turns until `until` (nothing else wakes the pump).
  void RunUntil(double until) {
    for (;;) {
      const double delay = PumpTimerDelayMs(d, now);
      if (delay == kPumpNoDeadline || now + delay > until) {
        now = until;
        return;
      }
      now += delay;
      PumpTimerFiredForChromium(d, now);
      Turn();
    }
  }
  size_t TurnsBetween(double from, double to) const {
    size_t n = 0;
    for (double t : turns) {
      n += t >= from && t < to;
    }
    return n;
  }
};

const int64_t kDelays[] = {1, 5, 16, 32, 33, 34, 100, 249, 250, 251, 1000, 5000};

// A pump on the real main run loop, scheduled by DewPumpTimer.h as DewMessagePump.mm does with the bound that follows
// activity: the timer fires, a turn runs (servicing Chromium's deadline if it has come, and the unreported tasks that
// have), and the turn arms the fallback. Unreported tasks are delayed work stock CEF never tells the pump about
// (MessagePumpExternal drops DoWork's next delayed run time): only a turn that happens to come after one runs it.
struct LoopPump {
  PumpTimer timer;
  CFRunLoopTimerRef cf = nullptr;
  double activity = -1e9;  // no activity yet
  std::vector<double> turns;           // when each turn started
  std::vector<double> deadline_turns;  // turns that serviced Chromium's deadline
  std::vector<double> unreported;      // due times of unreported tasks
  std::vector<double> ran;             // when each unreported task ran
  int chain_left = 0;                  // a task that runs posts the next unreported 16 ms task, this many more times
  bool post_on_next_turn = false;      // the next turn posts an unreported 16 ms task
  double posted_at = 0;

  explicit LoopPump(int64_t rest_bound_ms) {
    LoopPump* self = this;
    cf = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0,
                                         ^(CFRunLoopTimerRef) {
                                           self->timer.Fired(PumpClockMs());
                                           self->Turn();
                                         });
    CFRunLoopAddTimer(CFRunLoopGetMain(), cf, kCFRunLoopCommonModes);
    timer.Install(CFRunLoopGetMain(), cf, rest_bound_ms);
  }
  ~LoopPump() {
    CFRunLoopTimerInvalidate(cf);
    CFRelease(cf);
  }
  LoopPump(const LoopPump&) = delete;
  LoopPump& operator=(const LoopPump&) = delete;

  // A turn (the timer's, or the source's when called directly).
  void Turn() {
    const double now = PumpClockMs();
    turns.push_back(now);
    const bool serviced = timer.TakeDueChromium(now);
    if (serviced) {
      deadline_turns.push_back(now);
    }
    int posts = 0;
    for (auto it = unreported.begin(); it != unreported.end();) {
      if (*it <= now) {
        ran.push_back(now);
        if (chain_left > 0) {
          --chain_left;
          ++posts;
        }
        it = unreported.erase(it);
      } else {
        ++it;
      }
    }
    if (post_on_next_turn) {
      post_on_next_turn = false;
      posted_at = now;
      ++posts;
    }
    for (int i = 0; i < posts; ++i) {
      unreported.push_back(now + 16);
    }
    const double end = PumpClockMs();
    timer.ArmFallback(end, end - activity, false, serviced);
  }
  static void Run(double ms, CFStringRef mode = kCFRunLoopDefaultMode) {
    CFRunLoopRunInMode(mode, ms / 1000.0, false);
  }
};

// How late a real run-loop timer may fire on a loaded machine.
constexpr double kLateMs = 25;

}  // namespace

@interface PumpBoundTests : XCTestCase
@end

@implementation PumpBoundTests

// Immediate ScheduleWork (a delay of 0 or less) wakes the pump at once, through its source, never the timer.
- (void)testImmediateScheduleWorkWakesAtOnce {
  XCTAssertTrue(PumpWakesAtOnce(0));
  XCTAssertTrue(PumpWakesAtOnce(-1));
  XCTAssertFalse(PumpWakesAtOnce(1));
}

// Busy: 33 ms while input, motion or a load happened in the last 2 s, or the last turn used its whole slice.
- (void)testBusyKeepsThe33msBound {
  XCTAssertEqual(PumpFallbackBoundMs(0, false, kPumpIdleBoundMs), 33);
  XCTAssertEqual(PumpFallbackBoundMs(1999, false, kPumpIdleBoundMs), 33);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, true, kPumpIdleBoundMs), 33);  // a full-slice turn, long after any activity
  XCTAssertEqual(PumpFallbackBoundMs(2000, false, kPumpIdleBoundMs), 250);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, false, kPumpIdleBoundMs), 250);
}

// A positive Chromium delay fires no later than requested: whatever the activity, slice and fallback already armed.
- (void)testChromiumDelaysFireNoLaterThanRequested {
  const double sinces[] = {0, 1999, 2000, 1e9};
  for (int64_t delay : kDelays) {
    for (double since : sinces) {
      for (bool full : {false, true}) {
        for (int fallback = 0; fallback < 3; ++fallback) {  // none, armed before, armed after the request
          PumpDeadlines d;
          const double now = 1000;
          if (fallback == 1) {
            PumpArmFallback(d, now, since, full, false, kPumpIdleBoundMs);
          }
          PumpArmChromium(d, now, delay);
          if (fallback == 2) {
            PumpArmFallback(d, now, since, full, false, kPumpIdleBoundMs);
          }
          XCTAssertLessThanOrEqual(PumpTimerDelayMs(d, now), (double)delay, @"delay %lld since %g full %d fallback %d",
                                   delay, since, full, fallback);
          // Later, still before the deadline: the timer still fires no later than it.
          XCTAssertLessThanOrEqual(now + 0.5 + PumpTimerDelayMs(d, now + 0.5), now + (double)delay);
        }
      }
    }
  }
}

// A turn that runs before Chromium's deadline (its source, or the fallback) leaves it; the turn at it services it.
- (void)testATurnBeforeTheDeadlineKeepsIt {
  PumpDeadlines d;
  PumpArmChromium(d, 0, 100);
  XCTAssertFalse(PumpTakeDueChromium(d, 40));
  XCTAssertEqual(d.chromium, 100);
  XCTAssertFalse(PumpTakeDueChromium(d, 100 - kPumpTimerSlackMs / 2));  // just before it, within the timer's slack
  XCTAssertEqual(d.chromium, 100);
  XCTAssertTrue(PumpTakeDueChromium(d, 100));
  XCTAssertEqual(d.chromium, kPumpNoDeadline);
}

// The fallback never overwrites a pending Chromium timer: armed after it, before it, busy or idle, Chromium's deadline
// stays exactly where it was, and the timer never fires later than it.
- (void)testAFallbackNeverOverwritesAPendingChromiumTimer {
  for (int64_t delay : kDelays) {
    for (bool busy : {false, true}) {
      PumpDeadlines d;
      PumpArmChromium(d, 0, delay);
      PumpArmFallback(d, 0, busy ? 0 : 1e9, false, false, kPumpIdleBoundMs);
      XCTAssertEqual(d.chromium, (double)delay);
      XCTAssertEqual(PumpTimerDelayMs(d, 0), std::min((double)delay, busy ? 33.0 : 250.0));
      // The fallback fires first (a 1 s request at rest): Chromium's deadline is still there for the next timer.
      PumpTimerFiredForChromium(d, PumpTimerDelayMs(d, 0));
      XCTAssertEqual(d.chromium, (double)delay);
    }
  }
}

// Only Chromium moves its own deadline: a new positive delay replaces the old one, later or sooner (CEF: "any currently
// pending scheduled call should be cancelled").
- (void)testANewChromiumDelayReplacesItsOwn {
  PumpDeadlines d;
  PumpArmChromium(d, 0, 100);
  PumpArmChromium(d, 10, 300);
  XCTAssertEqual(d.chromium, 310);
  PumpArmChromium(d, 20, 5);
  XCTAssertEqual(d.chromium, 25);
}

// At rest: Chromium's own delay, up to 250 ms.
- (void)testAtRestThePumpWaitsForChromiumsDelayUpTo250ms {
  PumpDeadlines d;
  PumpArmFallback(d, 0, 1e9, false, false, kPumpIdleBoundMs);
  XCTAssertEqual(PumpTimerDelayMs(d, 0), 250);
  PumpArmChromium(d, 0, 100);
  XCTAssertEqual(PumpTimerDelayMs(d, 0), 100);
  PumpArmChromium(d, 0, 5000);
  XCTAssertEqual(PumpTimerDelayMs(d, 0), 250);
}

// An armed fallback only moves earlier: input after a 250 ms fallback brings the next turn to 33 ms; a quiet turn
// after a 33 ms fallback leaves it at 33 ms (it fires, and the one after it is 250 ms).
- (void)testAnArmedFallbackOnlyMovesEarlier {
  PumpDeadlines d;
  PumpArmFallback(d, 0, 1e9, false, false, kPumpIdleBoundMs);
  XCTAssertEqual(d.fallback, 250);
  PumpArmFallback(d, 10, 0, false, false, kPumpIdleBoundMs);
  XCTAssertEqual(d.fallback, 43);
  PumpArmFallback(d, 20, 1e9, false, false, kPumpIdleBoundMs);
  XCTAssertEqual(d.fallback, 43);
}

// A turn that serviced Chromium's deadline sets the fallback afresh from its end, later too (the old bound let
// Chromium's delay replace the watchdog): the next turn still comes within the bound of it.
- (void)testATurnThatServicedChromiumsDeadlineSetsTheFallbackFromItsEnd {
  PumpDeadlines d;
  PumpArmFallback(d, 0, 0, false, false, kPumpIdleBoundMs);
  XCTAssertEqual(d.fallback, 33);
  PumpArmFallback(d, 16, 0, false, true, kPumpIdleBoundMs);
  XCTAssertEqual(d.fallback, 49);
  PumpArmFallback(d, 20, 1e9, false, true, kPumpIdleBoundMs);  // at rest: the rest bound from this end
  XCTAssertEqual(d.fallback, 270);
  PumpArmFallback(d, 30, 0, false, true, kPumpIdleBoundMs);  // busy again: earlier
  XCTAssertEqual(d.fallback, 63);
}

// A deadline already passed fires at once; with nothing armed the timer is left alone.
- (void)testPassedAndMissingDeadlines {
  PumpDeadlines d;
  XCTAssertEqual(PumpTimerDelayMs(d, 0), kPumpNoDeadline);
  PumpArmChromium(d, 0, 10);
  XCTAssertEqual(PumpTimerDelayMs(d, 50), 0);
}

// The timer firing says whose deadline came, and clears the fallback it fired for; Chromium's waits for its turn.
- (void)testTheTimerFiringSaysWhoseDeadlineCame {
  PumpDeadlines d;
  PumpArmChromium(d, 0, 100);
  PumpArmFallback(d, 0, 0, false, false, kPumpIdleBoundMs);  // 33
  XCTAssertFalse(PumpTimerFiredForChromium(d, 33));
  XCTAssertEqual(d.fallback, kPumpNoDeadline);
  XCTAssertEqual(d.chromium, 100);
  XCTAssertTrue(PumpTimerFiredForChromium(d, 100));
  XCTAssertEqual(d.chromium, 100);  // cleared by the turn (PumpTakeDueChromium), not the timer
}

// Watchdog turns by what they found (pumpStats `watchdogTurns`).
- (void)testWatchdogTurnClassification {
  XCTAssertEqual(PumpClassifyWatchdogTurn(false, true, true), kPumpWatchdogEmpty);
  XCTAssertEqual(PumpClassifyWatchdogTurn(true, true, true), kPumpWatchdogDeadline);
  XCTAssertEqual(PumpClassifyWatchdogTurn(true, false, true), kPumpWatchdogContinuation);
  XCTAssertEqual(PumpClassifyWatchdogTurn(true, false, false), kPumpWatchdogUnexplained);
}

// MARK: The simulated pump

// At rest the pump wakes 4 times a second, not 30.
- (void)testAtRestThePumpWakesFourTimesASecond {
  SimPump p;
  p.Turn();
  p.RunUntil(10000);
  XCTAssertEqual(p.TurnsBetween(1000, 2000), 4u);
}

// Input keeps 33 ms turns for 2 s; then the pump relaxes to 250 ms.
- (void)testAfterInputThe33msBoundHoldsFor2s {
  SimPump p;
  p.activity = 0;
  p.Turn();
  p.RunUntil(4000);
  XCTAssertGreaterThanOrEqual(p.TurnsBetween(0, 1990), 59u);  // ≈ every 33 ms
  XCTAssertLessThanOrEqual(p.TurnsBetween(2100, 4000), 8u);    // ≈ every 250 ms
}

// Chromium asking every 16 ms while busy (an animation, a page's timers) brings no empty fallback turn in between, as
// with the old bound, where its delay replaced the watchdog; once it stops asking, the fallback comes 33 ms after its
// last turn.
- (void)testFrequentChromiumDelaysBringNoExtraFallbackTurns {
  for (int64_t rest : {kPumpBusyBoundMs, kPumpIdleBoundMs}) {
    SimPump p;
    p.rest_bound = rest;
    p.activity = 0;  // busy for 2 s: the 33 ms bound, whatever the rest bound
    p.Turn();
    p.reask_ms = 16;
    p.Chromium(16);
    p.RunUntil(1000);
    // Only Chromium's turns after the first (before this change: an empty fallback turn about every 33 ms too).
    XCTAssertGreaterThanOrEqual(p.deadline_turns.size(), 60u, @"rest %lld", rest);
    XCTAssertEqual(p.turns.size(), p.deadline_turns.size() + 1, @"rest %lld", rest);
    // Chromium stops asking: its last deadline is serviced, and the fallback follows 33 ms after that turn's end.
    p.reask_ms = 0;
    p.RunUntil(1100);
    const double last = p.deadline_turns.back();
    XCTAssertEqual(p.TurnsBetween(last + 1, last + 33), 0u, @"rest %lld", rest);
    XCTAssertEqual(p.TurnsBetween(last + 33, last + 34), 1u, @"rest %lld", rest);
  }
}

// A full-slice turn at rest gets its continuation within 33 ms, as without the bound.
- (void)testAFullSliceTurnAtRestGetsItsContinuationWithin33ms {
  SimPump p;
  p.Turn();
  p.RunUntil(5000);
  p.Turn(/*full=*/true);
  const double end = p.now;
  p.RunUntil(end + 40);
  XCTAssertEqual(p.TurnsBetween(end, end + 34), 1u);
}

// A 1 s Chromium delay at rest: fallbacks every 250 ms, and a turn exactly at the deadline that services it.
- (void)testALongChromiumDelayAtRestIsServicedOnTime {
  SimPump p;
  p.Turn();
  const double asked = p.now;
  p.Chromium(1000);
  p.RunUntil(asked + 1100);
  XCTAssertEqual(p.deadline_turns.size(), 1u);
  if (!p.deadline_turns.empty()) {
    XCTAssertEqualWithAccuracy(p.deadline_turns[0], asked + 1000, 1e-6);
  }
}

// Chromium's short delays at rest are each serviced at their deadline, never at the next fallback.
- (void)testShortChromiumDelaysAtRestAreServicedOnTime {
  for (int64_t delay : kDelays) {
    SimPump p;
    p.Turn();
    p.RunUntil(5000);
    const double asked = p.now;
    p.Chromium(delay);
    p.RunUntil(asked + delay + 300);
    XCTAssertEqual(p.deadline_turns.size(), 1u, @"delay %lld", delay);
    if (!p.deadline_turns.empty()) {
      // At the deadline, never before or after it.
      XCTAssertLessThanOrEqual(p.deadline_turns[0], asked + delay + 1e-6, @"delay %lld", delay);
      XCTAssertGreaterThanOrEqual(p.deadline_turns[0], asked + delay - 1e-6, @"delay %lld", delay);
    }
  }
}

// MARK: The pump's timer on the real run loop (DewPumpTimer.h)

// The default rest bound is 33 ms: at rest the fallback is the busy bound's; 250 ms only with DEW_PUMP_BOUND_REST=1.
- (void)testTheDefaultRestBoundIs33ms {
  XCTAssertEqual(PumpRestBoundMs(nullptr), 33);
  XCTAssertEqual(PumpRestBoundMs(""), 33);
  XCTAssertEqual(PumpRestBoundMs("0"), 33);
  XCTAssertEqual(PumpRestBoundMs("10"), 33);
  XCTAssertEqual(PumpRestBoundMs("1"), 250);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, false, PumpRestBoundMs(nullptr)), 33);
}

// The pump's install (DewMessagePump.mm, InstallForPump) reads the rest bound through PumpRestBoundMs: 250 ms only for
// DEW_PUMP_BOUND_REST=1 exactly. (perf-pump's idle test checks the running app's pump reports its arm's bound.)
- (void)testThePumpsInstallReadsTheRestBoundFromTheEnvironment {
  XCTAssertEqual(strcmp(kPumpRestBoundEnv, "DEW_PUMP_BOUND_REST"), 0);
  const char* before = getenv(kPumpRestBoundEnv);
  const std::string saved = before ? before : "";
  CFRunLoopTimerRef cf = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0,
                                              [](CFRunLoopTimerRef, void*) {}, nullptr);
  auto rest_bound = [&](const char* value) {
    if (value) {
      setenv(kPumpRestBoundEnv, value, 1);
    } else {
      unsetenv(kPumpRestBoundEnv);
    }
    PumpTimer t;
    t.InstallForPump(CFRunLoopGetMain(), cf);
    return t.rest_bound_ms();
  };
  XCTAssertEqual(rest_bound(nullptr), 33);
  XCTAssertEqual(rest_bound("0"), 33);
  XCTAssertEqual(rest_bound("10"), 33);
  XCTAssertEqual(rest_bound("1"), 250);
  // With CEF patch 0022 present, the default rest bound relaxes to 15000 ms (explicit "1" -> 250 ms, "0" -> 33 ms).
  auto rest_bound_0022 = [&](const char* value) {
    if (value) {
      setenv(kPumpRestBoundEnv, value, 1);
    } else {
      unsetenv(kPumpRestBoundEnv);
    }
    PumpTimer t;
    t.InstallForPump(CFRunLoopGetMain(), cf, /*has_patch_0022=*/true);
    return t.rest_bound_ms();
  };
  XCTAssertEqual(rest_bound_0022(nullptr), kPumpIdleBound0022Ms);
  XCTAssertEqual(rest_bound_0022(""), kPumpIdleBound0022Ms);
  XCTAssertEqual(rest_bound_0022("0"), 33);
  XCTAssertEqual(rest_bound_0022("1"), 250);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, false, kPumpIdleBound0022Ms), kPumpIdleBound0022Ms);
  XCTAssertEqual(PumpFallbackBoundMs(0, false, kPumpIdleBound0022Ms), 33);
  if (before) {
    setenv(kPumpRestBoundEnv, saved.c_str(), 1);
  } else {
    unsetenv(kPumpRestBoundEnv);
  }
  CFRelease(cf);
}

// The timer is set again only when the earlier deadline moves; once it has fired it is set again by the next turn.
- (void)testTheTimerIsSetOnlyWhenItsDeadlineMoves {
  LoopPump p(kPumpIdleBoundMs);
  const double asked = PumpClockMs();
  p.timer.ScheduleChromium(asked, 100);
  const CFAbsoluteTime set = CFRunLoopTimerGetNextFireDate(p.cf);
  XCTAssertLessThanOrEqual(set - CFAbsoluteTimeGetCurrent(), 0.100);
  // A fallback after it (at rest, 250 ms) leaves the timer exactly as it was.
  p.timer.ArmFallback(PumpClockMs(), 1e9, false, false);
  XCTAssertEqual(CFRunLoopTimerGetNextFireDate(p.cf), set);
  // A busy fallback (33 ms) before it moves the timer earlier; Chromium's deadline stays.
  p.timer.ArmFallback(PumpClockMs(), 0, false, false);
  XCTAssertLessThan(CFRunLoopTimerGetNextFireDate(p.cf), set);
  XCTAssertEqual(p.timer.deadlines().chromium, asked + 100);
  LoopPump::Run(150);
  XCTAssertEqual(p.deadline_turns.size(), 1u);
  if (!p.deadline_turns.empty()) {
    XCTAssertGreaterThanOrEqual(p.deadline_turns[0], asked + 100 - kPumpTimerSlackMs);
    XCTAssertLessThanOrEqual(p.deadline_turns[0], asked + 100 + kLateMs);
  }
  // After firing, each turn set it again (never left at its 1 h interval).
  XCTAssertLessThan(CFRunLoopTimerGetNextFireDate(p.cf) - CFAbsoluteTimeGetCurrent(), 0.250 + kLateMs / 1000);
}

// A fire within the timer's slack before Chromium's deadline (the run loop's clock and the pump's are read apart): the
// turn leaves the deadline (not come yet), and the timer, moved on by its 1 h interval, is set again for it, though the
// earlier deadline is still the one it was set for (Fired forgets that).
- (void)testAFireJustBeforeChromiumsDeadlineSetsTheTimerAgain {
  PumpTimer timer;
  PumpTimer* t = &timer;
  __block double deadline = 0;
  __block int fires = 0;
  __block bool first_for_chromium = false;
  __block bool first_took = true;
  __block int serviced = 0;
  CFRunLoopTimerRef cf = CFRunLoopTimerCreateWithHandler(
      kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0, ^(CFRunLoopTimerRef) {
        if (++fires == 1) {
          const double now = deadline - kPumpTimerSlackMs / 2;
          first_for_chromium = t->Fired(now);
          first_took = t->TakeDueChromium(now);
          t->ArmFallback(now, 1e9, false, first_took);
          CFRunLoopStop(CFRunLoopGetMain());  // stop before a second fire: the timer is read as this turn left it
          return;
        }
        const double now = PumpClockMs();
        t->Fired(now);
        const bool took = t->TakeDueChromium(now);
        serviced += took;
        t->ArmFallback(PumpClockMs(), 1e9, false, took);
      });
  CFRunLoopAddTimer(CFRunLoopGetMain(), cf, kCFRunLoopCommonModes);
  timer.Install(CFRunLoopGetMain(), cf, kPumpIdleBoundMs);
  const double asked = PumpClockMs();
  deadline = asked + 50;
  timer.ScheduleChromium(asked, 50);
  LoopPump::Run(1000);  // until the first fire stops it
  XCTAssertEqual(fires, 1);
  XCTAssertTrue(first_for_chromium);
  XCTAssertFalse(first_took);
  XCTAssertEqual(timer.deadlines().chromium, deadline);
  // Set again for Chromium's deadline (now), not left at the 1 h its interval moved it to.
  XCTAssertLessThan(CFRunLoopTimerGetNextFireDate(cf) - CFAbsoluteTimeGetCurrent(), 0.1);
  LoopPump::Run(50);
  XCTAssertEqual(serviced, 1);
  CFRunLoopTimerInvalidate(cf);
  CFRelease(cf);
}

// A delay Chromium asks for on another thread fires no later than asked, counted from when it asked, even when the
// main thread takes the request late.
- (void)testADelayFromAnotherThreadFiresNoLaterThanAsked {
  LoopPump p(kPumpIdleBoundMs);
  p.Turn();  // at rest: the fallback is 250 ms away
  LoopPump* pp = &p;
  __block double asked = 0;
  dispatch_semaphore_t sent = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    asked = PumpClockMs();
    pp->timer.ScheduleChromium(asked, 100);
    dispatch_semaphore_signal(sent);
  });
  dispatch_semaphore_wait(sent, DISPATCH_TIME_FOREVER);
  // The main thread is busy for 40 ms, more than the lateness allowed: counted from when the main thread takes the
  // request, the turn would come at asked + 40 + 100, past asked + 100 + kLateMs.
  usleep(40000);
  LoopPump::Run(150);
  XCTAssertEqual(p.deadline_turns.size(), 1u);
  if (!p.deadline_turns.empty()) {
    XCTAssertGreaterThanOrEqual(p.deadline_turns[0], asked + 100 - kPumpTimerSlackMs);
    XCTAssertLessThanOrEqual(p.deadline_turns[0], asked + 100 + kLateMs);
  }
}

// In a nested run loop in another common mode (a menu or a live resize's tracking loop), the timer fires, and a delay
// asked from another thread meanwhile reaches it.
- (void)testTheTimerFiresInANestedRunLoopMode {
  CFStringRef mode = CFSTR("DewPumpTestTracking");
  CFRunLoopAddCommonMode(CFRunLoopGetMain(), mode);
  LoopPump p(kPumpIdleBoundMs);
  p.Turn();
  LoopPump* pp = &p;
  __block double asked = 0;
  dispatch_semaphore_t sent = dispatch_semaphore_create(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                 dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                   asked = PumpClockMs();
                   pp->timer.ScheduleChromium(asked, 20);
                   dispatch_semaphore_signal(sent);
                 });
  __block bool nested = false;
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
    nested = true;
    LoopPump::Run(120, mode);
  });
  LoopPump::Run(5);  // runs the block, and the nested loop inside it
  // The worker and the block it posted have run before the pump goes away (even when the worker came late).
  dispatch_semaphore_wait(sent, DISPATCH_TIME_FOREVER);
  LoopPump::Run(5);
  XCTAssertTrue(nested);
  XCTAssertEqual(p.deadline_turns.size(), 1u);
  if (!p.deadline_turns.empty()) {
    XCTAssertGreaterThanOrEqual(p.deadline_turns[0], asked + 20 - kPumpTimerSlackMs);
    XCTAssertLessThanOrEqual(p.deadline_turns[0], asked + 20 + kLateMs);
  }
  // With 250 ms at rest the nested loop's 120 ms saw only Chromium's turn.
  XCTAssertEqual(p.turns.size(), 2u);
}

// An unreported 16 ms task posted during a turn at rest runs at the next fallback: within 33 ms by default; up to
// 250 ms with DEW_PUMP_BOUND_REST=1 (why that bound is opt-in until CEF patch 0022 reports such tasks).
- (void)testAnUnreportedTaskAtRestWaitsForTheFallback {
  for (int64_t rest : {kPumpBusyBoundMs, kPumpIdleBoundMs}) {
    LoopPump p(rest);
    p.Turn();
    LoopPump::Run(300);  // at rest
    p.post_on_next_turn = true;
    LoopPump::Run(2 * rest + 100);  // the next turn posts it; the one after runs it
    XCTAssertEqual(p.ran.size(), 1u, @"rest %lld", rest);
    if (p.ran.empty()) {
      continue;
    }
    const double late = p.ran[0] - (p.posted_at + 16);
    XCTAssertGreaterThanOrEqual(late, -kPumpTimerSlackMs);
    if (rest == kPumpBusyBoundMs) {
      XCTAssertLessThanOrEqual(late, 33 - 16 + kLateMs, @"by default");
    } else {
      XCTAssertGreaterThanOrEqual(late, 200, @"with the 250 ms rest bound");
    }
  }
}

// A background tab opened at rest (`dew open --background`: no input), modelled as a chain of six unreported 16 ms
// tasks after the open's own turn. The open marks activity (the dew command, the browser's creation), so with the
// 250 ms rest bound it keeps the 33 ms steps of the default; without that mark it would take about 250 ms a step.
- (void)testABackgroundTabOpenWithTheRestBoundOnAndOff {
  auto open = [](int64_t rest, bool marks_activity) {
    LoopPump p(rest);
    p.Turn();
    LoopPump::Run(300);  // at rest
    const double start = PumpClockMs();
    if (marks_activity) {
      p.activity = start;
    }
    p.chain_left = 5;
    p.post_on_next_turn = true;
    p.Turn();  // the open's own turn (its source)
    for (int i = 0; i < 40 && p.ran.size() < 6; ++i) {
      LoopPump::Run(50);
    }
    return p.ran.size() == 6 ? p.ran.back() - start : kPumpNoDeadline;
  };
  const double off = open(kPumpBusyBoundMs, true);
  const double on = open(kPumpIdleBoundMs, true);
  const double on_unmarked = open(kPumpIdleBoundMs, false);
  XCTAssertLessThan(off, 6 * (33 + kLateMs), @"off %.0f", off);
  XCTAssertLessThan(on, 6 * (33 + kLateMs), @"on %.0f", on);
  XCTAssertGreaterThan(on_unmarked, 5 * 200.0, @"on without the activity mark %.0f", on_unmarked);
}

// Microsecond external-pump scheduling (patch 0044) preserves sub-ms fractional deadlines instead of rounding up to
// integer milliseconds, and clamps non-positive delays to 0.
- (void)testChromiumMicrosecondFractionalDeadline {
  PumpDeadlines d;
  PumpArmChromiumMs(d, 100.0, 0.35);
  XCTAssertEqualWithAccuracy(d.chromium, 100.35, 1e-6);
  XCTAssertEqualWithAccuracy(PumpTimerDelayMs(d, 100.0), 0.35, 1e-6);
  PumpArmChromiumMs(d, 100.0, -2.5);
  XCTAssertEqualWithAccuracy(d.chromium, 100.0, 1e-6);
  XCTAssertEqualWithAccuracy(PumpTimerDelayMs(d, 100.0), 0.0, 1e-6);
}

// The timer's tolerance, so a long wait can share its wake with others: none under 50 ms (the busy bound, short
// Chromium delays); 10% above, at most 8 ms for Chromium's deadline; a fallback's never reaching past Chromium's later
// deadline. Set on the real timer with each new fire date.
- (void)testTheTimersToleranceLetsOnlyLongWaitsCoalesce {
  XCTAssertEqual(PumpTimerToleranceMs((double)kPumpBusyBoundMs, kPumpTimerFallback), 0);
  XCTAssertEqual(PumpTimerToleranceMs(49.9, kPumpTimerChromium), 0);
  XCTAssertEqual(PumpTimerToleranceMs(kPumpNoDeadline, kPumpTimerFallback), 0);
  XCTAssertEqualWithAccuracy(PumpTimerToleranceMs(50, kPumpTimerChromium), 5, 1e-9);
  XCTAssertEqual(PumpTimerToleranceMs(1000, kPumpTimerChromium), 8);
  XCTAssertEqualWithAccuracy(PumpTimerToleranceMs(250, kPumpTimerFallback), 25, 1e-9);
  XCTAssertEqualWithAccuracy(PumpTimerToleranceMs(60000, kPumpTimerFallback), 6000, 1e-9);
  PumpDeadlines d;
  XCTAssertEqual(PumpTimerToleranceMs(d, 0), 0, "nothing armed");
  d.fallback = 60000;
  XCTAssertEqualWithAccuracy(PumpTimerToleranceMs(d, 0), 6000, 1e-9, "the rest watchdog alone");
  d.chromium = 60100;
  XCTAssertEqualWithAccuracy(PumpTimerToleranceMs(d, 0), 100, 1e-9, "the fallback's stops at Chromium's later deadline");
  d.chromium = 1000;
  XCTAssertEqual(PumpTimerToleranceMs(d, 0), 8, "Chromium's deadline first");
  XCTAssertEqual(PumpTimerToleranceMs(d, 2000), 0, "a passed deadline fires at once");

  LoopPump p(kPumpIdleBound0022Ms);
  p.Turn();  // at rest: the 60 s watchdog
  XCTAssertEqualWithAccuracy(CFRunLoopTimerGetTolerance(p.cf), 6.0, 0.01);
  p.timer.ScheduleChromium(PumpClockMs(), 1000);
  XCTAssertEqualWithAccuracy(CFRunLoopTimerGetTolerance(p.cf), 0.008, 1e-6);
  p.timer.ArmFallback(PumpClockMs(), 0, false, false);  // busy: 33 ms, on time
  XCTAssertEqual(CFRunLoopTimerGetTolerance(p.cf), 0);
}

// The timer already set for the 60 s watchdog with 6 s of slack, then Chromium asks for a deadline 10 ms after it: the
// earlier deadline is the same, but the tolerance shrinks to 10 ms, or Chromium's would wait up to 6 s.
- (void)testAChromiumDeadlineJustAfterTheFallbackTightensItsTolerance {
  PumpDeadlines d;
  XCTAssertEqual(PumpTimerToleranceCapMs(d), kPumpNoDeadline);
  d.fallback = 60000;
  d.chromium = 60010;
  XCTAssertEqualWithAccuracy(PumpTimerToleranceCapMs(d), 10, 1e-9);
  d.chromium = 60000;
  XCTAssertEqual(PumpTimerToleranceCapMs(d), 8, "at the same time: Chromium's own 8 ms cap");
  d.chromium = 50000;
  XCTAssertEqual(PumpTimerToleranceCapMs(d), 8, "Chromium's first: its own 8 ms cap");

  LoopPump p(kPumpIdleBound0022Ms);
  p.Turn();  // at rest: the 60 s watchdog
  XCTAssertEqualWithAccuracy(CFRunLoopTimerGetTolerance(p.cf), 6.0, 0.01);
  const CFAbsoluteTime set = CFRunLoopTimerGetNextFireDate(p.cf);
  const double fallback = p.timer.deadlines().fallback;
  const double asked = PumpClockMs();
  p.timer.ScheduleChromiumMs(asked, fallback + 10 - asked);
  XCTAssertEqual(p.timer.deadlines().chromium, fallback + 10);
  XCTAssertLessThanOrEqual(CFRunLoopTimerGetTolerance(p.cf), 0.010 + 1e-6, "tightened to Chromium's deadline");
  XCTAssertEqualWithAccuracy(CFRunLoopTimerGetNextFireDate(p.cf), set, 0.005, "still for the fallback's deadline");
  // Nothing new after that: the timer is left alone (no re-set each turn for the same deadlines).
  const double tolerance = CFRunLoopTimerGetTolerance(p.cf);
  p.timer.ArmFallback(PumpClockMs(), 1e9, false, false);
  XCTAssertEqual(CFRunLoopTimerGetTolerance(p.cf), tolerance);

  // Chromium's deadline at exactly the watchdog's: the same fire date, and Chromium's 8 ms cap at most.
  LoopPump same(kPumpIdleBound0022Ms);
  same.Turn();
  XCTAssertEqualWithAccuracy(CFRunLoopTimerGetTolerance(same.cf), 6.0, 0.01);
  const double at = same.timer.deadlines().fallback;
  same.timer.ScheduleChromiumMs(0, at);  // asked at 0 for `at`: exactly the watchdog's deadline
  XCTAssertEqual(same.timer.deadlines().chromium, at);
  XCTAssertLessThanOrEqual(CFRunLoopTimerGetTolerance(same.cf), 0.008 + 1e-6, "tightened for Chromium's deadline");
  const double kept = CFRunLoopTimerGetTolerance(same.cf);
  same.timer.ArmFallback(PumpClockMs(), 1e9, false, false);
  XCTAssertEqual(CFRunLoopTimerGetTolerance(same.cf), kept, "and left alone after");
}

@end
