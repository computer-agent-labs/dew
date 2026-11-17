// External message pump: CEF's UI-thread work is driven from the main CFRunLoop so that
// NSApplication owns the loop (menus, modal panels, live resize all keep Chromium running).
//
// Immediate work uses a version-0 CFRunLoopSource (signalled from any thread); delayed work uses
// a CFRunLoopTimer. Both are registered in kCFRunLoopCommonModes (default, event tracking,
// modal panel). CefDoMessageLoopWork is never re-entered: nested calls are deferred.
//
// One CefDoMessageLoopWork (a turn) runs Chromium's tasks for at most a 10 ms slice (CEF's MessagePumpExternal,
// browser_message_loop.cc). When the slice ends with tasks still queued, Chromium counts on another turn and asks for
// none (its work deduplicator holds ScheduleWork until the next DoWork), so a backlog waits for the 33 ms watchdog.
// Taking the next turn sooner was measured and left out.
//
// Statistics (PumpStats, for the perf suites): every turn records its duration and what woke it; after a turn that used
// its whole slice, the wait until the next one. They never change what is scheduled: two clock reads and a few counters
// per turn. The run-loop observer that measures how long the main thread goes between Core Animation commit points is
// only installed once the statistics are first read.
//
// Freeze heartbeat (DewPumpWatch.mm): each turn also publishes its id and start time, which a background watchdog reads
// to report a turn stuck for seconds. It doesn't change what is scheduled either.
#import "DewInternal.h"

#include <mach/mach_time.h>

#include <algorithm>
#include <atomic>
#include <mutex>
#include <vector>

namespace dew {
namespace {

CFRunLoopRef g_main_loop = nullptr;
CFRunLoopSourceRef g_source = nullptr;
CFRunLoopTimerRef g_timer = nullptr;
std::atomic<bool> g_running{false};
// Atomic only so the freeze watchdog can read them off the main thread; the pump itself is main-thread only.
std::atomic<bool> g_in_work{false};
std::atomic<bool> g_reentered{false};
uint64_t g_work_count = 0;
// Launch marks (DEW_LAUNCH_MARKS=1 only): every turn's ms since the process started (main thread).
double g_launch_work_ms = 0;
double g_launch_work_max_ms = 0;
std::atomic<uint64_t> g_schedule_count{0};
double g_last_schedule = 0;

// Upper bound between pump iterations (cefclient's MainMessageLoopExternalPump uses the same 30 Hz bound).
// A 1 s bound, with the timer handler re-arming it unconditionally after each DoWork, cancelled delayed work
// Chromium had just scheduled during that DoWork, so delayed tasks waited up to 1 s (slow closes/loads under
// load, pages that stop loading after stress, ~1.3 s background-tab creation).
constexpr int64_t kWatchdogMs = 1000 / 30;
bool g_timer_pending = false;  // main thread only

bool g_pending_before_running = false;

void SetTimerOnMain(int64_t delay_ms);

// MARK: Statistics (main thread only, except the schedule counter)

// A turn this long used its whole slice (CEF's max_time_slice is 10 ms; a turn that ends with work left runs past it).
constexpr double kFullSliceMs = 9.5;

// What started a turn.
enum Wake : int {
  kWakeSource = 0,     // Chromium's ScheduleWork (the source, signalled from any thread)
  kWakeSelf,           // a deferred nested call (the source, signalled again by DoWork)
  kWakeChromiumTimer,  // Chromium's delayed work
  kWakeWatchdog,       // the 33 ms bound
  kWakeCount,
};
NSString* const kWakeNames[kWakeCount] = {@"source", @"self", @"chromiumTimer", @"watchdog"};
const char* const kWakeNamesC[kWakeCount] = {"source", "self", "chromiumTimer", "watchdog"};
bool g_source_self = false;         // the next source perform is DoWork's own request
Wake g_timer_wake = kWakeWatchdog;  // who armed the timer last
std::atomic<uint64_t> g_immediate_schedule_count{0};

double MsFromTicks(uint64_t ticks) {
  static const double scale = [] {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    return (double)tb.numer / tb.denom / 1e6;
  }();
  return ticks * scale;
}

struct Histogram {
  explicit Histogram(std::initializer_list<double> upper) : bounds(upper), counts(bounds.size() + 1) {}
  void Add(double ms) {
    ++counts[std::upper_bound(bounds.begin(), bounds.end(), ms) - bounds.begin()];
    sum_ms += ms;
    max_ms = std::max(max_ms, ms);
    recent_max_ms = std::max(recent_max_ms, ms);
  }
  NSDictionary* Snapshot() {
    NSMutableArray* b = [NSMutableArray array];
    NSMutableArray* c = [NSMutableArray array];
    uint64_t n = 0;
    for (double v : bounds) [b addObject:@(v)];
    for (uint64_t v : counts) {
      [c addObject:@(v)];
      n += v;
    }
    NSDictionary* d = @{@"boundsMs" : b, @"counts" : c, @"count" : @(n), @"sumMs" : @(sum_ms), @"maxMs" : @(max_ms),
                        @"recentMaxMs" : @(recent_max_ms)};
    recent_max_ms = 0;
    return d;
  }
  std::vector<double> bounds;  // bucket i holds bounds[i-1] <= ms < bounds[i]; the last one everything above
  std::vector<uint64_t> counts;
  double sum_ms = 0;
  double max_ms = 0;
  double recent_max_ms = 0;  // since the previous snapshot
};

struct Stats {
  Histogram turn{0.1, 0.5, 1, 2, 5, 9.5, 10.5, 12, 16, 25, 33, 50, 100};
  uint64_t wakes[kWakeCount] = {};
  uint64_t full = 0;
  // After a full turn: the wait until the next turn and what started it.
  Histogram after_full_gap{0.5, 1, 2, 5, 10, 20, 30, 36, 50, 100};
  uint64_t after_full_wakes[kWakeCount] = {};
  uint64_t after_full_then_full = 0;  // the next turn used its whole slice too (the backlog went on)
  uint64_t after_full_quiet = 0;      // no ScheduleWork in between (Chromium was holding its queued work)
  // Main-thread time between Core Animation commit points (the run loop about to sleep or exiting), sleep excluded.
  Histogram commit_gap{1, 2, 5, 10, 16.7, 25, 33, 50, 100, 250};
};
Stats g_stats;
bool g_last_full = false;
uint64_t g_last_end = 0;
uint64_t g_immediate_at_last_end = 0;
CFRunLoopObserverRef g_commit_observer = nullptr;
uint64_t g_commit_gap_start = 0;

// Quit (PumpQueueLooksEmpty): whether the last turn, from DoWork or PumpDrain, ended inside its slice (Chromium had no
// immediate task left) and the immediate-schedule count at its end. Main thread only; apart from the statistics.
// Kept only once the quit asks for it (PumpWatchQuit): browsing does no extra work per turn.
bool g_quit_watch = false;
bool g_turn_ended_full = true;
uint64_t g_immediate_at_turn_end = 0;

// |immediate_at_start|: the count before the turn. Work posted during it (after Chromium's last look at its queue, say)
// makes the turn count as not empty, since its wake-up would otherwise be taken into the baseline.
void NoteTurnEnd(uint64_t start, uint64_t end, uint64_t immediate_at_start) {
  g_immediate_at_turn_end = g_immediate_schedule_count.load(std::memory_order_relaxed);
  g_turn_ended_full = MsFromTicks(end - start) >= kFullSliceMs || g_immediate_at_turn_end != immediate_at_start;
}

void RecordStart(Wake wake, uint64_t start) {
  ++g_stats.wakes[wake];
  if (g_last_full) {
    g_stats.after_full_gap.Add(MsFromTicks(start - g_last_end));
    ++g_stats.after_full_wakes[wake];
    if (g_immediate_schedule_count.load(std::memory_order_relaxed) == g_immediate_at_last_end) {
      ++g_stats.after_full_quiet;
    }
  }
}

void RecordEnd(uint64_t start, uint64_t end) {
  const double ms = MsFromTicks(end - start);
  g_stats.turn.Add(ms);
  const bool full = ms >= kFullSliceMs;
  if (full) {
    ++g_stats.full;
    if (g_last_full) {
      ++g_stats.after_full_then_full;
    }
  }
  g_last_full = full;
  g_last_end = end;
  g_immediate_at_last_end = g_immediate_schedule_count.load(std::memory_order_relaxed);
}

void InstallCommitObserver() {
  // Ordered after Core Animation's commit observer (2000000), which runs on the same two activities.
  const CFOptionFlags activities = kCFRunLoopEntry | kCFRunLoopAfterWaiting | kCFRunLoopBeforeWaiting | kCFRunLoopExit;
  g_commit_observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, activities, true, 2000001, ^(CFRunLoopObserverRef, CFRunLoopActivity activity) {
        const uint64_t now = mach_absolute_time();
        if (activity == kCFRunLoopAfterWaiting) {
          g_commit_gap_start = now;  // asleep until now
        } else if (activity == kCFRunLoopEntry) {
          if (!g_commit_gap_start) {
            g_commit_gap_start = now;
          }
        } else {
          if (g_commit_gap_start) {
            g_stats.commit_gap.Add(MsFromTicks(now - g_commit_gap_start));
          }
          g_commit_gap_start = now;
        }
      });
  CFRunLoopAddObserver(g_main_loop, g_commit_observer, kCFRunLoopCommonModes);
}

NSDictionary* WakeDict(const uint64_t* wakes) {
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  for (int i = 0; i < kWakeCount; ++i) {
    d[kWakeNames[i]] = @(wakes[i]);
  }
  return d;
}

// MARK: Pump

void DoWork(Wake wake) {
  if (!g_running.load()) {
    // Chromium may request work while CefInitialize is still running (it can spin the run loop). Never
    // drop that request: Chromium de-duplicates ScheduleWork, so a lost wake-up stalls the UI thread.
    g_pending_before_running = true;
    return;
  }
  if (g_in_work) {
    g_reentered = true;
    PumpWatchNoteDeferred();
    return;
  }
  g_in_work = true;
  const uint64_t immediate_at_start = g_quit_watch ? g_immediate_schedule_count.load(std::memory_order_relaxed) : 0;
  const uint64_t start = mach_absolute_time();
  RecordStart(wake, start);
  PumpWatchTurnBegin(start, kWakeNamesC[wake]);
  @autoreleasepool {
    CefDoMessageLoopWork();
  }
  ++g_work_count;
  g_in_work = false;
  const uint64_t end = mach_absolute_time();
  if (LaunchMarksOn()) {
    const double ms = MsFromTicks(end - start);
    g_launch_work_ms += ms;
    g_launch_work_max_ms = std::max(g_launch_work_max_ms, ms);
    if (g_work_count == 1) {
      LaunchMark("engine.firstPumpTurnDone");
    }
  }
  PumpWatchTurnEnd(start, end);
  RecordEnd(start, end);
  if (g_quit_watch) {
    NoteTurnEnd(start, end, immediate_at_start);
  }
  if (g_reentered) {
    g_reentered = false;
    g_source_self = true;
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
  } else if (!g_timer_pending) {
    g_timer_wake = kWakeWatchdog;
    SetTimerOnMain(kWatchdogMs);
  }
}

// Replaces any pending delayed call (CEF: "any currently pending scheduled call should be cancelled").
void SetTimerOnMain(int64_t delay_ms) {
  if (delay_ms > kWatchdogMs) {
    delay_ms = kWatchdogMs;
  }
  g_timer_pending = true;
  CFRunLoopTimerSetNextFireDate(g_timer, CFAbsoluteTimeGetCurrent() + delay_ms / 1000.0);
}

}  // namespace

void PumpInstall() {
  if (g_source) {
    return;
  }
  g_main_loop = CFRunLoopGetMain();
  PumpWatchInstall(g_main_loop);
  CFRunLoopSourceContext ctx = {};
  ctx.perform = [](void*) {
    const Wake wake = g_source_self ? kWakeSelf : kWakeSource;
    g_source_self = false;
    DoWork(wake);
  };
  g_source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx);
  CFRunLoopAddSource(g_main_loop, g_source, kCFRunLoopCommonModes);
  g_timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0,
                                            ^(CFRunLoopTimerRef) {
                                              g_timer_pending = false;
                                              // DoWork re-arms the bound unless Chromium scheduled a timer itself.
                                              DoWork(g_timer_wake);
                                            });
  CFRunLoopAddTimer(g_main_loop, g_timer, kCFRunLoopCommonModes);
}

void PumpSetRunning(bool running) {
  g_running.store(running);
  if (!running) {
    PumpWatchStop();
  }
  if (running) {
    PumpWatchStart();
    g_pending_before_running = false;
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
    // Arm the watchdog from the start: never rely solely on Chromium's scheduling callbacks.
    g_timer_wake = kWakeWatchdog;
    SetTimerOnMain(kWatchdogMs);
  }
}

void PumpScheduleWork(int64_t delay_ms) {
  if (!g_source) {
    return;
  }
  g_schedule_count++;
  if (delay_ms <= 0) {
    g_immediate_schedule_count.fetch_add(1, std::memory_order_relaxed);
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
    return;
  }
  // A delay past the bound is clamped to it (SetTimerOnMain): that turn comes when the watchdog's would.
  const Wake wake = delay_ms > kWatchdogMs ? kWakeWatchdog : kWakeChromiumTimer;
  if (pthread_main_np()) {
    g_timer_wake = wake;
    SetTimerOnMain(delay_ms);
    return;
  }
  CFRunLoopPerformBlock(g_main_loop, kCFRunLoopCommonModes, ^{
    g_timer_wake = wake;
    SetTimerOnMain(delay_ms);
  });
  CFRunLoopWakeUp(g_main_loop);
}

void PumpDrain(double seconds) {
  PumpDrainUntil(seconds, nil);
}

bool PumpDrainUntil(double seconds, bool (^done)(void)) {
  const double end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end) {
    if (!g_in_work) {
      g_in_work = true;
      const uint64_t immediate_at_start = g_quit_watch ? g_immediate_schedule_count.load(std::memory_order_relaxed) : 0;
      const uint64_t start = mach_absolute_time();
      PumpWatchTurnBegin(start, "drain");
      @autoreleasepool {
        CefDoMessageLoopWork();
      }
      g_in_work = false;
      const uint64_t turnEnd = mach_absolute_time();
      PumpWatchTurnEnd(start, turnEnd);
      if (g_quit_watch) {
        NoteTurnEnd(start, turnEnd, immediate_at_start);
      }
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    // After the run-loop pass: Chromium closes windows with -performSelector:afterDelay: (default mode).
    if (done && done()) {
      return true;
    }
  }
  return false;
}

void PumpWatchQuit() {
  if (!g_quit_watch) {
    g_quit_watch = true;
    g_turn_ended_full = true;  // no turn watched yet
  }
}

bool PumpQueueLooksEmpty() {
  return g_quit_watch && !g_in_work && !g_turn_ended_full &&
         g_immediate_schedule_count.load(std::memory_order_relaxed) == g_immediate_at_turn_end;
}

bool PumpInWork() {
  return g_in_work.load();
}

bool PumpReentered() {
  return g_reentered.load();
}

void PumpLaunchTotals(double* ms, uint64_t* count, double* max_ms) {
  *ms = g_launch_work_ms;
  *count = g_work_count;
  *max_ms = g_launch_work_max_ms;
}

uint64_t PumpWorkCount() {
  return g_work_count;
}

uint64_t PumpScheduleCount() {
  return g_schedule_count.load();
}

NSDictionary* PumpStats() {
  if (!g_commit_observer && g_main_loop) {
    InstallCommitObserver();
  }
  Stats& s = g_stats;
  return @{
    @"fullSliceMs" : @(kFullSliceMs),
    @"watchdogMs" : @(kWatchdogMs),
    @"turns" : @(g_work_count),
    @"schedules" : @(g_schedule_count.load()),
    @"immediateSchedules" : @(g_immediate_schedule_count.load()),
    @"turn" : s.turn.Snapshot(),
    @"wakes" : WakeDict(s.wakes),
    @"full" : @(s.full),
    @"afterFullGap" : s.after_full_gap.Snapshot(),
    @"afterFullWakes" : WakeDict(s.after_full_wakes),
    @"afterFullThenFull" : @(s.after_full_then_full),
    @"afterFullQuiet" : @(s.after_full_quiet),
    @"commitGap" : s.commit_gap.Snapshot(),
  };
}

}  // namespace dew
