// The main-thread freeze recorder (Sources/DewEngine/Internal/DewMainFreeze.h), driven with a fake clock: the main
// thread's checkpoints and input on one timeline, the watcher's ticks on the delays it asks for, and the main thread's
// one-shot freeze timer (armed on waking, cancelled going to sleep) as the kernel runs it in DewMainFreeze.mm: it wakes
// the watcher when it fires, parked or mid-wait.
#import <XCTest/XCTest.h>

#include <mach/mach_time.h>

#include <functional>
#include <string>
#include <utility>
#include <vector>

#include "DewMainFreeze.h"

using namespace dew::mainfreeze;

namespace {

constexpr uint64_t kMs = 1000000;  // the fake clock counts nanoseconds

uint64_t T(double ms) {
  return (uint64_t)(ms * kMs);
}

bool Contains(const std::vector<std::string>& lines, const std::string& part) {
  for (const auto& l : lines) {
    if (l.find(part) != std::string::npos) {
      return true;
    }
  }
  return false;
}

std::string Joined(const std::vector<std::string>& lines) {
  std::string all;
  for (const auto& l : lines) {
    all += l + "\n";
  }
  return all;
}

Names FakeNames() {
  Names n;
  n.frame = [](uintptr_t pc, bool) { return Format("Dew +0x%llx f%llx", (unsigned long long)pc, (unsigned long long)pc); };
  n.function = [](uintptr_t pc, bool) { return Format("Dew f%llx", (unsigned long long)pc); };
  n.image_uuid = [](uintptr_t) { return std::string("Dew 00000000-0000-0000-0000-000000000001"); };
  return n;
}

Sample MakeSample(std::vector<uintptr_t> innermost_first, bool running = true) {
  Sample s;
  s.n = (int)innermost_first.size();
  s.running = running;
  for (int i = 0; i < s.n; ++i) {
    s.pcs[i] = innermost_first[i];
  }
  return s;
}

// The main thread's timeline and the watcher thread, on one fake clock.
class Sim {
 public:
  Clock clock;
  Beats beats;
  Watcher watcher;
  std::vector<Record> records;
  std::vector<uintptr_t> stack = {0x30, 0x30, 0x20, 0x10};  // innermost first (pc, link register, frames)
  bool waiting = false;                                        // the run loop asleep in a mode the observers don't see
  int samples_taken = 0;
  uint64_t now = 0;
  bool parked = false;
  int timer_fires = 0;  // the freeze timer waking the watcher

  Sim() {
    beats.Configure(clock);
    watcher.beats = &beats;
    watcher.Configure(clock);
    watcher.loop_waiting = [this] { return waiting; };
    watcher.sample = [this](Sample* s) {
      ++samples_taken;
      *s = MakeSample(stack);
      return true;
    };
    watcher.context = [](Context* c, bool end) {
      c->in_front = true;
      c->cores = end ? 8 : 0;
      c->main_cpu_ns = end ? 380 * kMs : 0;
    };
    watcher.event_name = [](int) { return std::string("a key press"); };
    watcher.emit = [this](const Record& r) { records.push_back(r); };
  }

  void Main(double ms, std::function<void()> fn) { timeline_.push_back({T(ms), std::move(fn)}); }
  void Checkpoint(double ms, int cp) {
    Main(ms, [this, ms, cp] { Note(cp, T(ms)); });
  }
  // A checkpoint at `at`, and what DewMainFreeze.mm does with the freeze timer.
  void Note(int cp, uint64_t at) {
    switch (beats.Note(cp, at)) {
      case kFreezeTimerArm:
        timer_ = at + beats.threshold();
        break;
      case kFreezeTimerCancel:
        timer_ = kNone;
        break;
      default:
        break;
    }
  }
  void Input(double ms, int kind, double made_ms) {
    Main(ms, [this, ms, kind, made_ms] { beats.NoteInput(kind, T(made_ms), T(ms)); });
  }
  // A busy turn from `from` (waking) to `to` (going to sleep), with one pass in between.
  void Busy(double from, double to) {
    Checkpoint(from, kAfterWaiting);
    Checkpoint(from + 0.1, kBeforeTimers);
    Checkpoint(to, kBeforeWaiting);
  }

  void RunUntil(double ms) {
    std::stable_sort(timeline_.begin() + next_main_, timeline_.end(),
                     [](const auto& a, const auto& b) { return a.first < b.first; });
    const uint64_t end = T(ms);
    for (;;) {
      // The watcher's next wake: the end of its own wait (none while parked) or the freeze timer, the earlier.
      const uint64_t wake = std::min(parked ? kNone : next_tick_, timer_);
      // The main thread's events up to it first (going to sleep at the timer's time cancels it).
      if (next_main_ < timeline_.size() && timeline_[next_main_].first <= std::min(wake, end)) {
        RunMain();
        continue;
      }
      if (wake > end) {
        break;
      }
      now = std::max(now, wake);
      if (wake == timer_) {
        timer_ = kNone;  // one-shot
        ++timer_fires;
      }
      parked = false;
      const uint64_t wait = watcher.Tick(now);
      if (wait == Watcher::kPark) {
        parked = true;
      } else {
        next_tick_ = now + std::max<uint64_t>(wait, 1);
      }
    }
  }

 private:
  void RunMain() {
    now = std::max(now, timeline_[next_main_].first);
    timeline_[next_main_].second();
    ++next_main_;
  }

  static constexpr uint64_t kNone = UINT64_MAX;
  std::vector<std::pair<uint64_t, std::function<void()>>> timeline_;
  size_t next_main_ = 0;
  uint64_t next_tick_ = 0;
  uint64_t timer_ = kNone;  // when the freeze timer fires, if armed
};

}  // namespace

@interface MainFreezeTests : XCTestCase
@end

@implementation MainFreezeTests

// What counts: the main thread 250 ms or more between two checkpoints while awake. Sleeping never does, however long; a
// slow commit (before going to sleep) and a slow event handler (between leaving a run loop and entering the next) do.
- (void)testAFreezeIsAGapBetweenCheckpointsWhileAwake {
  Beats b;
  b.Configure(Clock());
  b.Note(kAfterWaiting, T(1000));
  b.Note(kBeforeTimers, T(1001));
  b.Note(kBeforeWaiting, T(1002));
  b.Note(kAfterWaiting, T(9000));  // asleep 8 s
  XCTAssertEqual(b.stalls_total(), 0u, "sleep isn't a freeze");
  b.Note(kBeforeTimers, T(9400));  // held 400 ms
  XCTAssertEqual(b.stalls_total(), 1u);
  XCTAssertEqual(b.LastStall().start, T(9000));
  XCTAssertEqual(b.LastStall().end, T(9400));
  b.Note(kExit, T(9550));  // 150 ms: not one
  XCTAssertEqual(b.stalls_total(), 1u);
  b.Note(kEntry, T(9850));  // 300 ms between leaving a run loop and the next: the event's handler
  XCTAssertEqual(b.stalls_total(), 2u);
  b.Note(kBeforeTimers, T(9851));
  b.Note(kBeforeWaiting, T(10200));  // a commit of 349 ms before sleeping
  XCTAssertEqual(b.stalls_total(), 3u);
  XCTAssertEqual(b.stalls(0), 3u, "all three are 250-500 ms");
  XCTAssertEqual(b.longest_stall(), T(400));
}

// The proof the recorder works, at the lowest layer that can show it: a 400 ms hold and a 150 ms one make exactly one
// record, 400 ms long, sampled while it lasted, with the key press that waited for it.
- (void)testA400MsHoldIsRecordedOnceAndA150MsHoldIsNot {
  Sim sim;
  sim.Checkpoint(1000, kAfterWaiting);
  sim.Checkpoint(1001, kBeforeTimers);
  sim.Input(1401.5, kKey, 1100);  // pressed during the hold, handled after it
  sim.Checkpoint(1401, kBeforeWaiting);
  sim.Busy(2400, 2550);  // 150 ms
  sim.RunUntil(5000);
  XCTAssertEqual(sim.records.size(), 1u);
  const Record& r = sim.records[0];
  XCTAssertEqual(r.length, T(400));
  XCTAssertTrue(r.length_exact);
  XCTAssertEqual(r.start, T(1001));
  XCTAssertEqual(r.checkpoint, kBeforeTimers);
  XCTAssertEqual(r.detected, T(1001 + 250), "seen as it turned 250 ms long, not at the next 100 ms check");
  XCTAssertEqual(r.samples.size(), 8u, "every 20 ms from 250 ms in to its end at 400");
  XCTAssertEqual(r.waited[kKey], 1u);
  XCTAssertEqual(r.waited_max[kKey], T(301.5));
  XCTAssertEqual(r.waited[kClick], 0u);
  XCTAssertEqual(sim.beats.stalls_total(), 1u);
  const std::vector<std::string> lines = RecordLines(r, sim.clock, FakeNames());
  XCTAssertTrue(Contains(lines, "main thread held 0.40 s"), @"%s", Joined(lines).c_str());
  XCTAssertTrue(Contains(lines, "1 key press waited (longest 302 ms)"), @"%s", Joined(lines).c_str());
  XCTAssertTrue(Contains(lines, "input: Dew in front"));
  XCTAssertTrue(Contains(lines, "images: Dew 00000000-0000-0000-0000-000000000001"));
  // A check early in a gap waits exactly until it would turn 250 ms long, on time: not for the next 100 ms check, which
  // a loaded Mac can run late enough to miss a 300 ms freeze.
  Sim early;
  early.beats.Note(kAfterWaiting, T(1000));
  XCTAssertEqual(early.watcher.Tick(T(1010)), T(1250) - T(1010));
  XCTAssertTrue(early.watcher.urgent());
}

// While nothing freezes the watcher only reads: no samples, no records.
- (void)testNoSamplesWithoutAFreeze {
  Sim sim;
  for (int i = 0; i < 50; ++i) {
    sim.Busy(1000 + i * 100, 1000 + i * 100 + 40);
  }
  sim.RunUntil(7000);
  XCTAssertEqual(sim.samples_taken, 0);
  XCTAssertTrue(sim.records.empty());
}

// At most 6 records a rolling hour; the freezes past it are counted, and the next record says how many and how long.
- (void)testAtMostSixRecordsAnHour {
  Sim sim;
  for (int i = 0; i < 8; ++i) {
    sim.Busy(1000 + i * 1000, 1000 + i * 1000 + 300 + i);  // 300–307 ms
  }
  const double later = 1000 + 3600 * 1000.0 + 2000;  // the first two have left the rolling hour
  sim.Busy(later, later + 500);
  sim.RunUntil(later + 2000);
  XCTAssertEqual(sim.records.size(), 7u);
  for (size_t i = 0; i < 6; ++i) {
    XCTAssertEqual(sim.records[i].not_recorded, 0u);
  }
  const Record& last = sim.records[6];
  XCTAssertEqual(last.not_recorded, 2u);
  XCTAssertEqual(last.not_recorded_longest, T(8000 + 307) - T(8000 + 0.1), "the longest of the two past the limit");
  XCTAssertEqual(sim.watcher.not_recorded_total(), 2u);
  XCTAssertEqual(sim.beats.stalls_total(), 9u, "every freeze counted, recorded or not");
  XCTAssertTrue(Contains(RecordLines(last, sim.clock, FakeNames()), "not recorded since the last record"));
}

// The watcher parks as soon as the main thread sleeps; only the freeze timer (a wake that lasts 250 ms) wakes it, and
// it parks again once the main thread sleeps after the freeze.
- (void)testTheWatcherParksWhileTheMainThreadSleeps {
  Sim sim;
  sim.Busy(1000, 1010);
  sim.Busy(60000, 60400);  // a freeze right after a long sleep
  sim.RunUntil(61000);
  XCTAssertEqual(sim.watcher.parks(), 2u, "parked from the start, and again after the freeze ends");
  XCTAssertEqual(sim.timer_fires, 1, "the freeze's wake only");
  XCTAssertLessThan(sim.watcher.ticks(), 30u, "the freeze's checks and samples; none while parked");
  XCTAssertEqual(sim.records.size(), 1u, "and the freeze after waking is still caught");
  XCTAssertTrue(sim.parked);

  // The timer: armed on waking, kept through the wake's passes, cancelled going to sleep.
  Beats b;
  b.Configure(Clock());
  XCTAssertEqual(b.Note(kAfterWaiting, T(1)), kFreezeTimerArm, "the first checkpoint: awake");
  XCTAssertEqual(b.Note(kBeforeTimers, T(2)), kFreezeTimerKeep);
  XCTAssertEqual(b.Note(kBeforeWaiting, T(3)), kFreezeTimerCancel);
  XCTAssertEqual(b.Note(kBeforeWaiting, T(4)), kFreezeTimerKeep, "already asleep");
  XCTAssertEqual(b.Note(kAfterWaiting, T(300)), kFreezeTimerArm, "waking arms it again");
  XCTAssertEqual(b.Note(kExit, T(301)), kFreezeTimerKeep);
  XCTAssertEqual(b.Note(kEntry, T(302)), kFreezeTimerKeep, "a nested run loop's entry while awake");
  XCTAssertEqual(b.Note(kBeforeWaiting, T(303)), kFreezeTimerCancel);
}

// Idle: Chromium's timers wake the main thread every 300 ms for a few ms. None of those wakes reaches the watcher (no
// tick, no timer fire) in a minute of them; nor does one just under the threshold. A real hold among them is still
// caught on time, sampled and recorded once, and the watcher parks again for the short wakes after it.
- (void)testShortIdleWakesNeverWakeTheWatcher {
  Sim sim;
  sim.Busy(1000, 1004);
  sim.RunUntil(1100);
  XCTAssertTrue(sim.parked);
  const uint64_t ticks = sim.watcher.ticks();
  const uint64_t parks = sim.watcher.parks();
  for (int i = 1; i <= 200; ++i) {  // 60 s
    sim.Busy(1000 + i * 300, 1000 + i * 300 + 5);
  }
  const double near = 1000 + 202 * 300;
  sim.Busy(near, near + 249);  // a wake 1 ms under the threshold
  sim.RunUntil(near + 600);
  XCTAssertEqual(sim.watcher.ticks() - ticks, 0u, "no watcher wake in a minute of short wakes");
  XCTAssertEqual(sim.watcher.parks(), parks);
  XCTAssertEqual(sim.timer_fires, 0);
  XCTAssertEqual(sim.samples_taken, 0);
  XCTAssertTrue(sim.records.empty());

  const double hold = near + 1000;
  sim.Busy(hold, hold + 400);
  for (int i = 1; i <= 10; ++i) {
    sim.Busy(hold + 400 + i * 300, hold + 400 + i * 300 + 5);
  }
  sim.RunUntil(hold + 1000);
  XCTAssertEqual(sim.timer_fires, 1);
  XCTAssertEqual(sim.records.size(), 1u);
  if (!sim.records.empty()) {
    const Record& r = sim.records[0];
    XCTAssertEqual(r.length, T(hold + 400) - T(hold + 0.1));
    XCTAssertEqual(r.detected, T(hold + 0.1) + T(250), "seen as it turned 250 ms long");
    XCTAssertFalse(r.samples.empty());
  }
  XCTAssertEqual(sim.watcher.parks(), parks + 1, "parked again after it");
  const uint64_t after = sim.watcher.ticks();
  sim.RunUntil(hold + 4000);
  XCTAssertEqual(sim.watcher.ticks(), after, "and the short wakes after it don't wake it either");
  XCTAssertEqual(sim.timer_fires, 1);
}

// Asleep in a run loop whose mode the observers aren't in (a private one): no checkpoints, but not a freeze.
- (void)testANestedRunLoopAsleepIsNotAFreeze {
  Sim sim;
  sim.Checkpoint(1000, kAfterWaiting);
  sim.Checkpoint(1001, kEntry);
  sim.waiting = true;
  sim.RunUntil(3000);
  XCTAssertTrue(sim.records.empty());
  XCTAssertEqual(sim.samples_taken, 0);
  XCTAssertEqual(sim.watcher.nested_waits(), 1u);
  // Back from it 2.6 s later: the gap isn't counted as a freeze either.
  sim.Main(3500, [&sim] { sim.waiting = false; });
  sim.Checkpoint(3600, kExit);
  sim.RunUntil(4000);
  XCTAssertEqual(sim.beats.stalls_total(), 0u);
  XCTAssertEqual(sim.beats.longest_stall(), 0u);
  // Busy in it, then asleep: the samples so far are dropped and the hour's budget isn't spent on it.
  Sim busy;
  busy.Checkpoint(1000, kAfterWaiting);
  busy.Checkpoint(1001, kEntry);
  busy.Main(1500, [&busy] { busy.waiting = true; });
  busy.RunUntil(3000);
  XCTAssertTrue(busy.records.empty());
  XCTAssertGreaterThan(busy.samples_taken, 0);
  XCTAssertEqual(busy.watcher.nested_waits(), 1u);
  for (int i = 0; i < 6; ++i) {
    busy.Busy(4000 + i * 1000, 4000 + i * 1000 + 300);
  }
  busy.Main(3500, [&busy] { busy.waiting = false; });
  busy.Checkpoint(3600, kExit);
  busy.Checkpoint(3601, kBeforeWaiting);
  busy.RunUntil(12000);
  XCTAssertEqual(busy.records.size(), 6u, "all six recorded: the nested wait took none of the hour's");
  XCTAssertEqual(busy.beats.stalls_total(), 6u, "the six counted; the nested wait isn't");
  XCTAssertLessThan(busy.beats.longest_stall(), T(400));

  // The gap ends, and main goes to sleep in its own loop, between the watcher's read of the checkpoint and its look at
  // the run loop: a freeze that ended, not a nested wait. Both when it's first seen and while it's being sampled.
  Sim seen;
  seen.Checkpoint(1000, kAfterWaiting);
  seen.Checkpoint(1001, kBeforeTimers);
  seen.watcher.loop_waiting = [&seen] {
    seen.Note(kBeforeWaiting, seen.now);
    return true;
  };
  seen.RunUntil(3000);
  XCTAssertEqual(seen.watcher.nested_waits(), 0u);
  XCTAssertEqual(seen.records.size(), 1u);
  XCTAssertEqual(seen.beats.stalls_total(), 1u);
  Sim sampling;
  sampling.Checkpoint(1000, kAfterWaiting);
  sampling.Checkpoint(1001, kBeforeTimers);
  int looks = 0;
  sampling.watcher.loop_waiting = [&sampling, &looks] {
    if (++looks < 4) {
      return false;
    }
    sampling.Note(kBeforeWaiting, sampling.now);
    return true;
  };
  sampling.RunUntil(3000);
  XCTAssertEqual(sampling.watcher.nested_waits(), 0u);
  XCTAssertEqual(sampling.records.size(), 1u, "recorded, not dropped as a nested wait");
  XCTAssertTrue(!sampling.records.empty() && !sampling.records[0].samples.empty(), "with its samples");
}

// A sample taken as the freeze ended isn't kept: only this freeze's stacks.
- (void)testASampleAfterTheEndIsDropped {
  Sim sim;
  sim.Checkpoint(1000, kAfterWaiting);
  sim.Checkpoint(1001, kBeforeTimers);
  sim.watcher.sample = [&sim](Sample* s) {
    ++sim.samples_taken;
    *s = MakeSample(sim.stack);
    if (sim.samples_taken == 3) {
      sim.Note(kBeforeWaiting, sim.now);  // it ended while the third was taken
    }
    return true;
  };
  sim.RunUntil(3000);
  XCTAssertEqual(sim.records.size(), 1u);
  XCTAssertEqual(sim.records[0].samples.size(), 2u);
}

// How late input reached the main thread, by kind: bucketed, its maximum kept; events without a real time are skipped.
- (void)testInputDelaysAreBucketedByKind {
  Beats b;
  b.Configure(Clock());
  b.NoteInput(kKey, T(1000), T(1010));    // 10 ms
  b.NoteInput(kKey, T(1000), T(1040));    // 40 ms
  b.NoteInput(kKey, T(1000), T(1120));    // 120 ms
  b.NoteInput(kScroll, T(1000), T(2500)); // 1.5 s
  b.NoteInput(kKey, 0, T(3000));          // a synthesized event with no time
  b.NoteInput(kKey, T(4000), T(3000));    // from the future
  b.NoteInput(kClick, T(1), T(70000));    // over a minute: not a real delay
  XCTAssertEqual(b.delays(kKey, 0), 1u);
  XCTAssertEqual(b.delays(kKey, 2), 1u);
  XCTAssertEqual(b.delays(kKey, 4), 1u);
  XCTAssertEqual(b.delays(kScroll, kDelayBuckets - 1), 1u);
  uint64_t keys = 0;
  for (int i = 0; i < kDelayBuckets; ++i) {
    keys += b.delays(kKey, i);
  }
  XCTAssertEqual(keys, 3u);
  XCTAssertEqual(b.input_max(kKey), T(120));
  XCTAssertEqual(b.input_max(kClick), 0u);
  XCTAssertEqual(b.NoteDispatching(10), -1, "nothing being handled");
  XCTAssertEqual(b.NoteDispatching(1), 10, "a nested sendEvent returns the outer one's");
  b.RestoreDispatching(10);
  XCTAssertEqual(b.dispatching(), 10);
}

// The samples folded into a call tree from the outermost frame: counts per node, rare branches left out, indented only
// where it branches; the innermost functions counted apart.
- (void)testSamplesFoldIntoACallTree {
  std::vector<Sample> samples;
  for (int i = 0; i < 6; ++i) {
    samples.push_back(MakeSample({0xA1, 0x30, 0x30, 0x20, 0x10}));  // the link register equal to the first frame: once
  }
  for (int i = 0; i < 3; ++i) {
    samples.push_back(MakeSample({0xB1, 0xB0, 0x31, 0x20, 0x10}));
  }
  samples.push_back(MakeSample({0xC1, 0xC0, 0x32, 0x20, 0x10}));  // 1 of 10: kept (10%)
  const std::vector<std::string> tree = CallTree(samples, FakeNames(), 0.2);
  const std::string all = Joined(tree);
  XCTAssertTrue(Contains(tree, "10 Dew +0x10 "), @"%s", all.c_str());
  XCTAssertTrue(Contains(tree, "10 Dew +0x20 "));
  XCTAssertTrue(Contains(tree, "  6 Dew +0x30 "), "indented: it branches here");
  XCTAssertTrue(Contains(tree, "  3 Dew +0x31 "));
  XCTAssertFalse(Contains(tree, "Dew +0x32 "), "1 of 10 is under 20%");
  XCTAssertEqual(std::count(all.begin(), all.end(), '\n'), 7, "0x10, 0x20, then 0x30>0xA1 and 0x31>0xB0>0xB1");
  const auto innermost = Innermost(samples, FakeNames());
  XCTAssertEqual(innermost[0].first, "Dew fa1");
  XCTAssertEqual(innermost[0].second, 6u);
  XCTAssertEqual(innermost.size(), 3u);
}

@end
