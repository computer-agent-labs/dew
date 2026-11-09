// The pump's freeze heartbeat (Sources/DewEngine/Internal/DewPumpWatch.h), driven with a fake clock.
#import <XCTest/XCTest.h>

#include <mach/mach_time.h>

#include <condition_variable>
#include <mutex>
#include <thread>

#include "DewPumpWatch.h"

using namespace dew::pumpwatch;

namespace {

constexpr uint64_t kS = kNsPerSecond;
constexpr uint64_t kMs = kNsPerMs;

Turn MakeTurn(uint64_t id, uint64_t start_ns) {
  Turn t;
  t.id = id;
  t.start_ns = start_ns;
  t.wake = "source";
  return t;
}

bool Contains(const std::vector<std::string>& lines, const std::string& part) {
  for (const auto& l : lines) {
    if (l.find(part) != std::string::npos) {
      return true;
    }
  }
  return false;
}

double NsPerTick() {
  mach_timebase_info_data_t tb;
  mach_timebase_info(&tb);
  return (double)tb.numer / tb.denom;
}

}  // namespace

// A thread stuck in here is what the sampler must find (exported so dladdr can name it).
extern "C" __attribute__((noinline, visibility("default"))) void DewPumpWatchTestBlockedHere(std::mutex* m,
                                                                                            std::condition_variable* cv,
                                                                                            bool* go) {
  std::unique_lock<std::mutex> lock(*m);
  cv->wait(lock, [go] { return *go; });
}

@interface PumpWatchTests : XCTestCase
@end

@implementation PumpWatchTests

- (void)testTheActiveTurnRecordReadsBackAndClears {
  ActiveTurn record;
  XCTAssertEqual(record.Read().id, 0u);
  Turn t = MakeTurn(7, 1234);
  t.loop_wakes_at_start = 5;
  t.deferred_at_start = 9;
  record.Begin(t);
  const Turn r = record.Read();
  XCTAssertEqual(r.id, 7u);
  XCTAssertEqual(r.start_ns, 1234u);
  XCTAssertEqual(std::string(r.wake), "source");
  XCTAssertEqual(r.loop_wakes_at_start, 5u);
  XCTAssertEqual(r.deferred_at_start, 9u);
  record.End();
  XCTAssertEqual(record.Read().id, 0u);
}

- (void)testATurnIsReportedOnceAfterTwoSeconds {
  Detector d;
  const Turn t = MakeTurn(1, 10 * kS);
  XCTAssertFalse(d.Check(t, 10 * kS));
  XCTAssertFalse(d.Check(t, 11 * kS));
  XCTAssertFalse(d.Check(t, 12 * kS - 1), "just under the threshold");
  XCTAssertTrue(d.Check(t, 12 * kS));
  XCTAssertFalse(d.Check(t, 13 * kS), "one report per turn");
  XCTAssertFalse(d.Check(t, 140 * kS), "also when it goes on for minutes");
  XCTAssertEqual(d.long_turns(), 1u);
  XCTAssertEqual(d.reports(), 1u);
  XCTAssertFalse(d.Check(Turn{}, 200 * kS), "no turn running");
  XCTAssertFalse(d.Check(MakeTurn(2, 300 * kS), 299 * kS), "a clock read before the turn's start");
}

- (void)testReportsAreSpacedAndCapped {
  Detector d;
  XCTAssertTrue(d.Check(MakeTurn(1, 0), 3 * kS));
  // The next long turn inside the minute is held back, and reported once the gap has passed if it still runs.
  XCTAssertFalse(d.Check(MakeTurn(2, 50 * kS), 52 * kS));
  XCTAssertFalse(d.Check(MakeTurn(2, 50 * kS), 62 * kS));
  XCTAssertEqual(d.long_turns(), 2u, "counted once");
  XCTAssertTrue(d.Check(MakeTurn(2, 50 * kS), 63 * kS));
  XCTAssertFalse(d.Check(MakeTurn(2, 50 * kS), 140 * kS), "once per turn");
  uint64_t at = 200 * kS;
  for (uint64_t id = 3; id < 40; ++id, at += 61 * kS) {
    d.Check(MakeTurn(id, at), at + 3 * kS);
  }
  XCTAssertEqual(d.reports(), d.max_reports, "at most max_reports a run");
  XCTAssertEqual(d.long_turns(), 39u);
}

// Menus held open for seconds run inside a turn and can use up the budget: a real freeze still gets reported at 30 s.
- (void)testALongFreezeIsReportedAfterTheBudgetIsSpent {
  Detector d;
  uint64_t at = 0;
  for (uint64_t id = 1; id <= 10; ++id, at += 61 * kS) {
    XCTAssertTrue(d.Check(MakeTurn(id, at), at + 3 * kS));
  }
  XCTAssertFalse(d.Check(MakeTurn(11, at), at + 3 * kS), "budget spent");
  XCTAssertFalse(d.Check(MakeTurn(11, at), at + 29 * kS));
  XCTAssertTrue(d.Check(MakeTurn(11, at), at + 30 * kS), "a 30 s turn is reported anyway");
  XCTAssertFalse(d.Check(MakeTurn(12, at + 40 * kS), at + 69 * kS), "29 s inside the gap: held back");
  XCTAssertTrue(d.Check(MakeTurn(12, at + 40 * kS), at + 71 * kS), "inside the gap too, at 30 s");
  XCTAssertTrue(d.Check(MakeTurn(13, at + 80 * kS), at + 111 * kS));
  XCTAssertFalse(d.Check(MakeTurn(14, at + 120 * kS), at + 151 * kS), "at most max_escalations of those");
  XCTAssertEqual(d.reports(), 13u);
}

- (void)testABlockedPipeWriteOutsideATurnIsNamed {
  Snapshot s;
  s.turn = MakeTurn(kOutsideTurn | 5, 10 * kS);
  s.now_ns = 13 * kS;
  s.pipe_writing = true;
  s.pipe_method = "Target.createTarget";
  s.pipe_bytes = 120;
  s.pipe_write_running_ns = 3 * kS;
  const auto lines = ReportLines(1, s);
  XCTAssertTrue(Contains(lines, "no pump turn is running: a browser-pipe write on the main thread has been blocking for 3.0 s"),
                @"%s", lines[0].c_str());
  XCTAssertTrue(Contains(lines, "writing Target.createTarget (120 bytes)"));
  Detector d;
  XCTAssertTrue(d.Check(s.turn, 12 * kS));
}

- (void)testTheWatchSamplesOnlyWhenItReports {
  uint64_t clock = 0;
  ActiveTurn record;
  int snapshots = 0;
  std::vector<std::vector<std::string>> written;
  Watch w;
  w.now = [&] { return clock; };
  w.read_turn = [&] { return record.Read(); };
  w.snapshot = [&](const Turn& t, uint64_t now_ns) {
    ++snapshots;
    Snapshot s;
    s.turn = t;
    s.now_ns = now_ns;
    s.in_work = true;
    s.depth = 2;
    s.modes = {1, 2};
    s.samples = {{"libsystem_kernel.dylib +0x1000 mach_msg2_trap + 8", "AppKit +0x2000 -[NSMenu _popUpMenu] + 40"}};
    return s;
  };
  w.write = [&](const std::vector<std::string>& lines, uint32_t, const Turn&) { written.push_back(lines); };

  // Idle, then short turns: nothing.
  for (int i = 0; i < 5; ++i, clock += kS) {
    w.Tick();
  }
  for (uint64_t id = 1; id <= 100; ++id) {
    record.Begin(MakeTurn(id, clock));
    clock += 5 * kMs;
    w.Tick();
    record.End();
  }
  XCTAssertEqual(snapshots, 0);

  // One turn stuck for 130 s, checked every second.
  record.Begin(MakeTurn(101, clock));
  for (int i = 0; i < 130; ++i) {
    clock += kS;
    w.Tick();
  }
  record.End();
  XCTAssertEqual(snapshots, 1);
  XCTAssertEqual(written.size(), 1u);
  XCTAssertEqual(w.ticks(), 235u);
  const auto& lines = written[0];
  XCTAssertTrue(Contains(lines, "pump freeze #1: turn 101 (woken by source) has been running 2.0 s"), @"%s",
                lines[0].c_str());
  XCTAssertTrue(Contains(lines, "run loop depth (common modes) 2: default > event tracking (a menu or a drag)"));
  XCTAssertTrue(Contains(lines, "-[NSMenu _popUpMenu]"));
  for (const auto& l : lines) {
    XCTAssertEqual(l.rfind("pump freeze #1:", 0), 0u, @"every line names its report: %s", l.c_str());
  }
}

- (void)testTheReportNamesThePipeWriteWithoutItsParameters {
  Snapshot s;
  s.turn = MakeTurn(3, 100 * kS);
  s.now_ns = 103 * kS;
  s.pipe_writing = true;
  s.pipe_method = "Storage.clearDataForOrigin";
  s.pipe_bytes = 88;
  s.pipe_write_running_ns = 2900 * kMs;
  s.has_last_write = true;
  s.last_write_method = "Target.getTargets";
  s.last_write_bytes = 40;
  s.last_write_took_ns = 20000;
  s.last_write_ago_ns = 5 * kS;
  Event e;
  e.kind = kEventPipeWrite;
  e.at_ns = 99 * kS;
  e.method = "Target.getTargets";
  e.bytes = 40;
  e.took_ns = 20000;
  Event entry;
  entry.kind = kEventLoopEntry;
  entry.at_ns = 100 * kS + 250 * kMs;
  entry.depth = 2;
  entry.mode = 3;
  s.recent = {e, entry};
  s.samples = {{"a"}, {"a"}, {"b"}};
  const auto lines = ReportLines(2, s);
  XCTAssertTrue(Contains(lines, "browser pipe: writing Storage.clearDataForOrigin (88 bytes) for 2900.0 ms"));
  XCTAssertTrue(Contains(lines, "last write Target.getTargets (40 bytes) took 0.02 ms, 5.0 s ago"));
  XCTAssertTrue(Contains(lines, "-1.000 s pipe write Target.getTargets (40 bytes)"));
  XCTAssertTrue(Contains(lines, "+0.250 s entered modal panel, depth 2"));
  XCTAssertTrue(Contains(lines, "sample 2: same as the one before"));
  XCTAssertTrue(Contains(lines, "sample 3:"));
  XCTAssertFalse(Contains(lines, "turn ended"));
  s.samples.resize(1);
  s.turn_ended = true;
  s.symbols_missing = true;
  const auto ended = ReportLines(2, s);
  XCTAssertTrue(Contains(ended, "the turn ended after 1 of the main thread's samples"));
  XCTAssertTrue(Contains(ended, "no symbol names (dyld didn't answer in time)"));
  XCTAssertFalse(Contains(ended, "sample 2"));
  XCTAssertFalse(Contains(lines, "origin"), "no parameters");
}

- (void)testTheRingKeepsTheLatestEventsInOrder {
  Ring<4> ring;
  XCTAssertTrue(ring.Snapshot().empty());
  const std::string long_name(80, 'x');
  for (int i = 1; i <= 10; ++i) {
    ring.Add(kEventPipeWrite, (uint64_t)i, 0, 0, (uint64_t)i, 0, long_name.data(), long_name.size());
  }
  const auto events = ring.Snapshot();
  XCTAssertEqual(events.size(), 4u);
  XCTAssertEqual(events.front().at_ns, 7u);
  XCTAssertEqual(events.back().at_ns, 10u);
  XCTAssertEqual(events.back().method.size(), kNameWords * 8 - 1, "names are cut, never overrun");
}

// A reader never gets one turn's id with another's fields, while the main thread starts and ends turns as fast as it can.
- (void)testReadsAreConsistentWhileTurnsChange {
  ActiveTurn record;
  std::atomic<bool> stop{false};
  std::thread writer([&] {
    for (uint64_t id = 1; !stop.load(); ++id) {
      Turn t = MakeTurn(id, id * 10);
      t.deferred_at_start = id * 3;
      record.Begin(t);
      record.End();
    }
  });
  uint64_t seen = 0;
  for (int i = 0; i < 2000000; ++i) {
    const Turn t = record.Read();
    if (t.id) {
      ++seen;
      if (t.start_ns != t.id * 10 || t.deferred_at_start != t.id * 3) {
        XCTFail(@"torn read: id %llu start %llu", (unsigned long long)t.id, (unsigned long long)t.start_ns);
        break;
      }
    }
  }
  stop.store(true);
  writer.join();
  NSLog(@"consistent reads of a running turn: %llu", (unsigned long long)seen);
}

- (void)testTheSamplerFindsWhereABlockedThreadWaits {
  std::mutex m;
  std::condition_variable cv;
  bool go = false;
  std::atomic<thread_act_t> port{MACH_PORT_NULL};
  std::atomic<uintptr_t> top{0};
  std::thread blocked([&] {
    top.store((uintptr_t)pthread_get_stackaddr_np(pthread_self()));
    port.store(pthread_mach_thread_np(pthread_self()));
    DewPumpWatchTestBlockedHere(&m, &cv, &go);
  });
  while (!port.load()) {
    std::this_thread::yield();
  }
  usleep(50000);  // in the wait by now
  uintptr_t pcs[48];
  const int n = SampleThread(port.load(), top.load(), pcs, 48);
  Images images;
  images.LoadFromDyld();
  std::vector<std::string> frames;
  for (int i = 0; i < n; ++i) {
    frames.push_back(FrameText(pcs[i], images) + " " + SymbolName(pcs[i], i > 0));
  }
  {
    std::lock_guard<std::mutex> lock(m);
    go = true;
  }
  cv.notify_all();
  blocked.join();
  XCTAssertGreaterThan(n, 3);
  XCTAssertTrue(Contains(frames, "DewPumpWatchTestBlockedHere"), @"%s", [self joined:frames].UTF8String);
  XCTAssertTrue(Contains(frames, "libsystem_kernel.dylib +0x"), "the wait itself, named from the image table");
  XCTAssertGreaterThan(images.count(), 10u);
  for (const auto& f : frames) {
    XCTAssertEqual(f.find('/'), std::string::npos, @"image names only, never folders: %s", f.c_str());
  }
  XCTAssertEqual(SampleThread(pthread_mach_thread_np(pthread_self()), top.load(), pcs, 48), 0, "never its own thread");
  XCTAssertEqual(SampleThread(MACH_PORT_NULL, 0, pcs, 48), 0);
}

- (void)testFramesAreNamedFromTheImageTable {
  Images images;
  images.Add(0x1000, 0x2000, "/Users/someone/Applications/Dew.app/Contents/MacOS/Dew");
  XCTAssertEqual(FrameText(0x1234, images), "Dew +0x234", "the image's name only");
  XCTAssertEqual(FrameText(0x2000, images), "0x2000", "outside every image: the address");
}

- (NSString*)joined:(const std::vector<std::string>&)frames {
  std::string all;
  for (const auto& f : frames) {
    all += f + "\n";
  }
  return @(all.c_str());
}

// What a run-loop entry and exit costs with an observer doing what the heartbeat's does (copy the mode, compare it,
// count), against none: measured on a run loop that has nothing to do.
- (void)testRunLoopObserverCost {
  auto run = [](int n) {
    const uint64_t t0 = mach_absolute_time();
    for (int i = 0; i < n; ++i) {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
    }
    return (mach_absolute_time() - t0) * NsPerTick() / n;
  };
  constexpr int kRuns = 200000;
  CFRunLoopSourceContext ctx = {};
  ctx.perform = [](void*) {};
  CFRunLoopSourceRef source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx);  // a mode with a source runs
  CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
  run(10000);
  const double bare = run(kRuns);
  __block uint64_t entries = 0;
  CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, kCFRunLoopEntry | kCFRunLoopExit | kCFRunLoopAfterWaiting, true, LONG_MIN,
      ^(CFRunLoopObserverRef, CFRunLoopActivity activity) {
        if (activity == kCFRunLoopEntry) {
          CFStringRef mode = CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent());
          if (mode && CFEqual(mode, kCFRunLoopDefaultMode)) {
            ++entries;
          }
          if (mode) {
            CFRelease(mode);
          }
        }
      });
  CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopCommonModes);
  const double observed = run(kRuns);
  CFRunLoopRemoveObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopCommonModes);
  CFRelease(observer);
  CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
  CFRelease(source);
  NSLog(@"run-loop pass: %.0f ns bare, %.0f ns with the heartbeat's observer (%+.0f ns)", bare, observed,
        observed - bare);
  XCTAssertEqual(entries, (uint64_t)kRuns);
}

// What the heartbeat adds to each pump turn: Begin and End of the record (a few atomic stores).
- (void)testPerTurnCost {
  ActiveTurn record;
  constexpr int kTurns = 10000000;
  const uint64_t t0 = mach_absolute_time();
  for (int i = 1; i <= kTurns; ++i) {
    Turn t;
    t.id = (uint64_t)i;
    t.start_ns = (uint64_t)i;
    t.wake = "source";
    record.Begin(t);
    record.End();
  }
  const double ns = (mach_absolute_time() - t0) * NsPerTick() / kTurns;
  Ring<32> ring;
  const uint64_t t1 = mach_absolute_time();
  for (int i = 0; i < kTurns; ++i) {
    ring.Add(kEventLoopEntry, (uint64_t)i, 2, 2, 0, 0, nullptr, 0);
  }
  const double ring_ns = (mach_absolute_time() - t1) * NsPerTick() / kTurns;
  NSLog(@"freeze heartbeat: %.1f ns per pump turn, %.1f ns per ring event", ns, ring_ns);
  XCTAssertLessThan(ns, 2000.0, "a loose bound: the number above is the measurement");
  XCTAssertLessThan(ring_ns, 4000.0);
}

@end
