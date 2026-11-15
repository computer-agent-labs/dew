// The message pump's bound that follows activity (Sources/DewEngine/Internal/DewPumpBound.h): the policy, and a
// simulated pump driven by it, for each of its invariants.
#import <XCTest/XCTest.h>

#include <vector>

#include "DewPumpBound.h"

using namespace dew;

namespace {

// A pump on a simulated clock, scheduled only by DewPumpBound.h, as DewMessagePump.mm does with the bound that follows
// activity: the timer fires at PumpTimerDelayMs, each turn takes `turn_ms` and, after it, arms the fallback.
struct SimPump {
  PumpDeadlines d;
  double now = 0;
  double activity = -1e9;  // no activity yet
  bool last_full = false;
  double turn_ms = 0.05;
  std::vector<double> turns;           // when each turn started
  std::vector<double> deadline_turns;  // turns that serviced Chromium's deadline

  void Turn(bool full = false) {
    turns.push_back(now);
    if (PumpTakeDueChromium(d, now)) {
      deadline_turns.push_back(now);
    }
    now += turn_ms;
    last_full = full;
    PumpArmFallback(d, now, now - activity, last_full);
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
  XCTAssertEqual(PumpFallbackBoundMs(0, false), 33);
  XCTAssertEqual(PumpFallbackBoundMs(1999, false), 33);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, true), 33);  // a full-slice turn, long after any activity
  XCTAssertEqual(PumpFallbackBoundMs(2000, false), 250);
  XCTAssertEqual(PumpFallbackBoundMs(1e9, false), 250);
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
            PumpArmFallback(d, now, since, full);
          }
          PumpArmChromium(d, now, delay);
          if (fallback == 2) {
            PumpArmFallback(d, now, since, full);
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
      PumpArmFallback(d, 0, busy ? 0 : 1e9, false);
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
  PumpArmFallback(d, 0, 1e9, false);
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
  PumpArmFallback(d, 0, 1e9, false);
  XCTAssertEqual(d.fallback, 250);
  PumpArmFallback(d, 10, 0, false);
  XCTAssertEqual(d.fallback, 43);
  PumpArmFallback(d, 20, 1e9, false);
  XCTAssertEqual(d.fallback, 43);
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
  PumpArmFallback(d, 0, 0, false);  // 33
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

@end
