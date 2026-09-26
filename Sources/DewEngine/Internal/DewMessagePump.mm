// External message pump: CEF's UI-thread work is driven from the main CFRunLoop so that
// NSApplication owns the loop (menus, modal panels, live resize all keep Chromium running).
//
// Immediate work uses a version-0 CFRunLoopSource (signalled from any thread); delayed work uses
// a CFRunLoopTimer. Both are registered in kCFRunLoopCommonModes (default, event tracking,
// modal panel). CefDoMessageLoopWork is never re-entered: nested calls are deferred.
#import "DewInternal.h"

#include <atomic>
#include <mutex>

namespace dew {
namespace {

CFRunLoopRef g_main_loop = nullptr;
CFRunLoopSourceRef g_source = nullptr;
CFRunLoopTimerRef g_timer = nullptr;
std::atomic<bool> g_running{false};
bool g_in_work = false;
bool g_reentered = false;
uint64_t g_work_count = 0;
std::atomic<uint64_t> g_schedule_count{0};
double g_last_schedule = 0;

// Upper bound between pump iterations (cefclient's MainMessageLoopExternalPump uses the same 30 Hz bound).
// It used to be 1 s, and the timer handler re-armed it unconditionally after each DoWork — cancelling delayed
// work Chromium had just scheduled during that DoWork, so delayed tasks waited up to 1 s (slow closes/loads under
// load, "pages stop loading after stress", ~1.3 s background-tab creation).
constexpr int64_t kWatchdogMs = 1000 / 30;
bool g_timer_pending = false;  // main thread only

bool g_pending_before_running = false;

void SetTimerOnMain(int64_t delay_ms);

void DoWork() {
  if (!g_running.load()) {
    // Chromium may request work while CefInitialize is still running (it can spin the run loop). Never
    // drop that request: Chromium de-duplicates ScheduleWork, so a lost wake-up stalls the UI thread.
    g_pending_before_running = true;
    return;
  }
  if (g_in_work) {
    g_reentered = true;
    return;
  }
  g_in_work = true;
  @autoreleasepool {
    CefDoMessageLoopWork();
  }
  ++g_work_count;
  g_in_work = false;
  if (g_reentered) {
    g_reentered = false;
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
  } else if (!g_timer_pending) {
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
  CFRunLoopSourceContext ctx = {};
  ctx.perform = [](void*) { DoWork(); };
  g_source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx);
  CFRunLoopAddSource(g_main_loop, g_source, kCFRunLoopCommonModes);
  g_timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0,
                                            ^(CFRunLoopTimerRef) {
                                              g_timer_pending = false;
                                              // DoWork re-arms the bound unless Chromium scheduled a timer itself.
                                              DoWork();
                                            });
  CFRunLoopAddTimer(g_main_loop, g_timer, kCFRunLoopCommonModes);
}

void PumpSetRunning(bool running) {
  g_running.store(running);
  if (running) {
    g_pending_before_running = false;
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
    // Arm the watchdog from the start: never rely solely on Chromium's scheduling callbacks.
    SetTimerOnMain(kWatchdogMs);
  }
}

void PumpScheduleWork(int64_t delay_ms) {
  if (!g_source) {
    return;
  }
  g_schedule_count++;
  if (delay_ms <= 0) {
    CFRunLoopSourceSignal(g_source);
    CFRunLoopWakeUp(g_main_loop);
    return;
  }
  if (pthread_main_np()) {
    SetTimerOnMain(delay_ms);
    return;
  }
  CFRunLoopPerformBlock(g_main_loop, kCFRunLoopCommonModes, ^{
    SetTimerOnMain(delay_ms);
  });
  CFRunLoopWakeUp(g_main_loop);
}

void PumpDrain(double seconds) {
  const double end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end) {
    if (!g_in_work) {
      g_in_work = true;
      @autoreleasepool {
        CefDoMessageLoopWork();
      }
      g_in_work = false;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
  }
}

uint64_t PumpWorkCount() {
  return g_work_count;
}

uint64_t PumpScheduleCount() {
  return g_schedule_count.load();
}

}  // namespace dew
