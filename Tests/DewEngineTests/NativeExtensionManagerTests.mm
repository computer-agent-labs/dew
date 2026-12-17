// The native extension manager (Chromium patch 0086) or the hidden chrome://extensions page
// (Sources/DewEngine/Internal/DewNativeExtensionManager.h): which one runs, the native list read as the page's was, and
// the guards around the engine's answers (account switches, startup, deadlines, the page opened on demand).
#import <XCTest/XCTest.h>

#include <dlfcn.h>

#include <vector>

#include "DewNativeExtensionManager.h"
#include "DewPatchExports.h"

using namespace dew::extmanager;

// Stand-ins under the names the patch exports (docs/engine-cef-patches/pending/0086-native-extension-manager.patch).
extern "C" __attribute__((used, visibility("default"))) int dew_native_extension_manager_v2() { return 1; }
extern "C" __attribute__((used, visibility("default"))) uint64_t dew_extension_manager_list_v2(const char*, int, void*, void*) { return 0; }
extern "C" __attribute__((used, visibility("default"))) uint64_t dew_extension_manager_watch_v2(const char*, void*, void*) { return 0; }
extern "C" __attribute__((used, visibility("default"))) void dew_extension_manager_unwatch_v2(uint64_t) {}
extern "C" __attribute__((used, visibility("default"))) uint64_t dew_extension_manager_operate_v2(const char*, const char*, int,
                                                                                                const char*, int, void*, void*) {
  return 0;
}
extern "C" __attribute__((used, visibility("default"))) void dew_extension_manager_cancel_v2(uint64_t) {}

static std::vector<uint64_t> g_cancelled;
static void RecordCancel(uint64_t job) {
  g_cancelled.push_back(job);
}

@interface NativeExtensionManagerTests : XCTestCase
@end

@implementation NativeExtensionManagerTests

- (void)setUp {
  g_cancelled.clear();
}

- (void)testTheEngineWithThePatchRunsNativeUnlessTheSwitchSaysTheHiddenPage {
  XCTAssertEqual(ChooseBackend(true, nullptr), Backend::kNative);
  XCTAssertEqual(ChooseBackend(true, "1"), Backend::kHiddenPage, @"DEW_ENGINE_NO_NATIVE_EXT_MANAGER=1: the A/B arm");
  XCTAssertEqual(ChooseBackend(true, "yes"), Backend::kHiddenPage);
  XCTAssertEqual(ChooseBackend(true, "0"), Backend::kNative, @"=0 is off");
  XCTAssertEqual(ChooseBackend(true, ""), Backend::kNative, @"set empty is off");
  // Today's release engine has no 0086: the hidden page, whatever the switch says.
  XCTAssertEqual(ChooseBackend(false, nullptr), Backend::kHiddenPage);
  XCTAssertEqual(ChooseBackend(false, "0"), Backend::kHiddenPage);
}

- (void)testAnEngineMissingAnyExportIsAnEngineWithout0086 {
  int x = 0;
  const void* p = &x;
  XCTAssertTrue(ExportsComplete(1, p, p, p, p, p));
  XCTAssertFalse(ExportsComplete(0, p, p, p, p, p), @"no marker");
  XCTAssertFalse(ExportsComplete(2, p, p, p, p, p), @"a marker of another version");
  XCTAssertFalse(ExportsComplete(1, nullptr, p, p, p, p));
  XCTAssertFalse(ExportsComplete(1, p, p, p, p, nullptr), @"no cancel: a timed-out job could still change the profile");
  // The names the app looks up are the ones the patch exports (here, the stand-ins'): a typo would leave every engine
  // on the hidden page without a word.
  for (const char* name : {kMarkerExport, kListExport, kWatchExport, kUnwatchExport, kOperateExport, kCancelExport}) {
    XCTAssertNotEqual(dew::PatchExport(RTLD_DEFAULT, name), nullptr, @"%s", name);
  }
}

- (void)testAnEscalatedDisabledExtensionListsWhatItAsksForBeyondItsGrants {
  NSString* json = @"["
                    // An update asked for history beyond its granted tabs: added = the new one only.
                    "{\"id\":\"aaaa\",\"state\":\"DISABLED\",\"escalated\":true,\"perms\":[\"Read your tabs\"],"
                    "\"warnings\":[\"Read your tabs\",\"Read your history\"]},"
                    // Its warnings are all among its grants (phrased the same): added = all of them.
                    "{\"id\":\"bbbb\",\"state\":\"DISABLED\",\"escalated\":true,\"perms\":[\"Read your tabs\"],"
                    "\"warnings\":[\"Read your tabs\"]},"
                    // Not escalated (a blocklisted or component one never is: management doesn't list it), or enabled.
                    "{\"id\":\"cccc\",\"state\":\"BLOCKLISTED\",\"escalated\":false,\"known\":false,\"warnings\":[\"x\"]},"
                    "{\"id\":\"dddd\",\"state\":\"ENABLED\",\"escalated\":true,\"perms\":[],\"warnings\":[\"x\"],\"added\":[\"x\"]},"
                    // No id: dropped.
                    "{\"name\":\"no id\"}"
                    "]";
  NSArray<NSDictionary*>* items = ItemsFromNativeList(json);
  XCTAssertEqual(items.count, (NSUInteger)4);
  XCTAssertEqualObjects(items[0][@"added"], @[ @"Read your history" ]);
  XCTAssertEqualObjects(items[1][@"added"], @[ @"Read your tabs" ]);
  XCTAssertNil(items[2][@"added"], @"applyExtensionItems: reads `added` as needing approval");
  XCTAssertEqualObjects(items[2][@"known"], @NO, @"its permissions read as unknown, as management's");
  XCTAssertNil(items[3][@"added"]);
  XCTAssertNil(ItemsFromNativeList(nil), @"the profile went");
  XCTAssertNil(ItemsFromNativeList(@"{}"));
  XCTAssertEqualObjects(ItemsFromNativeList(@"[]"), @[], @"no extensions is a list");
}

- (void)testAListAskedBeforeAnAccountSwitchIsNeverApplied {
  NSString* a = @"/Dew/Accounts/a/Default";
  NSString* b = @"/Dew/Accounts/b/Default";
  XCTAssertTrue(ListReplyIsCurrent(4, 4, a, a));
  // Page-route permission accept requires this refresh to apply a valid list for the same account and profile.
  XCTAssertTrue(PageAcceptListIsFresh(true, 4, 4, a, a));
  XCTAssertFalse(PageAcceptListIsFresh(false, 4, 4, a, a), @"failed refresh must not arm approval even if cache exists");
  XCTAssertFalse(PageAcceptListIsFresh(true, 4, 5, a, a), @"account switch invalidates approval");
  XCTAssertFalse(PageAcceptListIsFresh(true, 4, 4, a, b), @"profile path change invalidates approval");
  XCTAssertFalse(ListReplyIsCurrent(4, 5, a, a), @"the account switched (and back) while it ran");
  XCTAssertFalse(ListReplyIsCurrent(4, 4, a, b), @"another shared profile now");
  XCTAssertFalse(ListReplyIsCurrent(4, 4, nil, a));
  XCTAssertFalse(ListReplyIsCurrent(4, 4, a, nil));
  // The workspace sync removes copies only on a list read for this account during it.
  XCTAssertTrue(SyncMayRemove(4, 4, 10, 11));
  XCTAssertFalse(SyncMayRemove(4, 4, 10, 10), @"its refresh applied nothing (dropped, failed): the list may be the last account's");
  XCTAssertFalse(SyncMayRemove(4, 5, 10, 12), @"the account changed during the sync");
}

- (void)testAChangeRightAfterStartupIsRefreshed {
  // The engine sends READY on its own, then each change as CHANGED (never folded into READY): a change between the
  // first list and the first call is a CHANGED call, and refreshes.
  XCTAssertFalse(WatchEventRefreshes(kWatchReady));
  XCTAssertTrue(WatchEventRefreshes(kWatchChanged));
  XCTAssertFalse(WatchEventRefreshes(kWatchEnded));
}

- (void)testATimedOutCallCancelsItsJobAndDropsTheLateAnswer {
  PendingCall late;
  late.Started(7);
  XCTAssertTrue(late.DeadlinePassed(&RecordCancel), @"the caller hears the failure");
  XCTAssertTrue(g_cancelled == std::vector<uint64_t>{7}, @"the engine's job is canceled: it can't change the profile later");
  XCTAssertFalse(late.EngineAnswered(), @"the engine's later answer isn't delivered");

  PendingCall prompt;
  prompt.Started(8);
  XCTAssertTrue(prompt.EngineAnswered());
  XCTAssertFalse(prompt.DeadlinePassed(&RecordCancel), @"answered: the deadline does nothing");
  XCTAssertTrue(g_cancelled == std::vector<uint64_t>{7}, @"a job that answered isn't canceled");

  PendingCall never;  // didn't start (job 0): nothing to cancel
  XCTAssertTrue(never.DeadlinePassed(&RecordCancel));
  XCTAssertEqual(g_cancelled.size(), (size_t)1);
}

- (void)testTheTemporaryPageClosesOnlyWhenNothingHoldsIt {
  TemporaryPageHolds holds;
  const uint64_t report = holds.Hold();  // the developer report
  const uint64_t update = holds.Hold();  // a test's update check
  XCTAssertEqual(holds.Release(report), (uint64_t)0, @"still held: no close armed");
  XCTAssertEqual(holds.Release(report), (uint64_t)0, @"a second release of one hold releases nothing");
  XCTAssertEqual(holds.holds(), (size_t)1);
  const uint64_t armed = holds.Release(update);
  XCTAssertNotEqual(armed, (uint64_t)0);
  XCTAssertTrue(holds.CloseMayRun(armed));
  const uint64_t again = holds.Hold();  // taken again before the close ran
  XCTAssertFalse(holds.CloseMayRun(armed), @"never closed under a call");
  const uint64_t rearmed = holds.Release(again);
  XCTAssertFalse(holds.CloseMayRun(armed), @"the earlier close stays stale");
  XCTAssertTrue(holds.CloseMayRun(rearmed));
}

- (void)testALateReleaseAfterAnAccountSwitchNeverFreesTheNewAccountsHold {
  TemporaryPageHolds holds;
  const uint64_t crx = holds.Hold();  // the last account's packed install, still running
  holds.Reset();                      // account switch: its page closed with its profile
  const uint64_t report = holds.Hold();  // the new account's developer report
  XCTAssertEqual(holds.Release(crx), (uint64_t)0, @"the old install's late release frees nothing");
  XCTAssertEqual(holds.holds(), (size_t)1, @"the new account's hold stands");
  XCTAssertNotEqual(holds.Release(report), (uint64_t)0);
}

- (void)testAWorkspaceCopyIsRemovedOnlyIfStillGoneFromTheSharedProfile {
  // A workspace list after a switch is dropped like a shared one (ListReplyIsCurrent, above).
  XCTAssertFalse(ListReplyIsCurrent(4, 5, @"/Dew/Accounts/a/Isolated/w", @"/Dew/Accounts/a/Isolated/w"));
  XCTAssertTrue(RemovalStillWanted(4, 4, false));
  XCTAssertFalse(RemovalStillWanted(4, 4, true), @"back in the shared profile while earlier steps ran: kept");
  XCTAssertFalse(RemovalStillWanted(4, 5, false), @"the account changed: kept");
}

- (void)testQueuedWorkspaceRemovalsAreCancelledWhenTheirReasonGoes {
  PendingRemovals removals;
  removals.Add(11, @"aaaa");
  removals.Add(12, @"bbbb");
  removals.Add(0, @"cccc");  // never started: nothing to cancel
  XCTAssertEqual(removals.count(), (size_t)2);
  // A fresh shared list has bbbb again (reinstalled while the removal waited): its removal is canceled, aaaa's not.
  XCTAssertTrue(removals.TakeBackIn([NSSet setWithArray:@[ @"bbbb", @"zzzz" ]]) == std::vector<uint64_t>{12});
  XCTAssertTrue(removals.TakeBackIn([NSSet setWithArray:@[ @"bbbb" ]]).empty(), @"canceled once");
  // An account switch: every one still waiting.
  removals.Add(13, @"dddd");
  XCTAssertTrue(removals.TakeAll() == (std::vector<uint64_t>{11, 13}));
  XCTAssertEqual(removals.count(), (size_t)0);
  // An answered removal isn't canceled later.
  removals.Add(14, @"eeee");
  removals.Remove(14);
  XCTAssertTrue(removals.TakeAll().empty());
}

- (void)testTheEngineGivesUpBeforeTheAppStopsWaiting {
  // The engine's own deadline (checked inside Chromium right before any change) plus the incognito reload wait ends
  // before the app's: a change the engine made is always answered while the app still waits, and past the engine's
  // deadline nothing changes, so the app's later "failed" is never followed by a change.
  XCTAssertLessThan(kEngineDeadlineMs + kReloadWaitMs, (int)(kAppDeadlineSeconds * 1000));
  XCTAssertGreaterThan(kEngineDeadlineMs, 0, @"0 would mean no deadline in the engine");
}

- (void)testOperationsAnswerNilForSuccessAsThePageCallsDid {
  XCTAssertNil(OperationError(kOperationDone, nil));
  XCTAssertNil(OperationError(kOperationUnchanged, nil), @"already so, or not changeable");
  XCTAssertNil(OperationError(kOperationNotBack, nil), @"incognito changed; the reload is slow");
  XCTAssertEqualObjects(OperationError(kOperationFailed, @"version changed"), @"version changed");
  XCTAssertEqualObjects(OperationError(kOperationFailed, nil), @"extension management unavailable");
  XCTAssertEqualObjects(OperationError(kOperationProfileGone, nil), @"profile gone");
  XCTAssertNotNil(OperationError(kOperationCancelled, nil), @"canceled: not done");
  XCTAssertNotNil(OperationError(kOperationNotStarted, nil));
}

- (void)testWatchRefreshTrackerSuppressesDuplicatePostOperationRefresh {
  WatchRefreshTracker tracker;
  XCTAssertFalse(tracker.HasPendingWatchEvent());

  // Dew's own toggle emits a watch event before its post-operation refresh starts: once applied, the 250 ms watch
  // timer has nothing left to refresh.
  tracker.NoteWatchEvent();
  XCTAssertTrue(tracker.HasPendingWatchEvent());
  const uint64_t s1 = tracker.BeginRefresh();
  tracker.RefreshApplied(s1);
  XCTAssertFalse(tracker.HasPendingWatchEvent(), @"already covered by the applied refresh");

  // A new external change (e.g. chrome.runtime.reload()) arriving while a refresh is in flight stays pending.
  tracker.NoteWatchEvent();
  const uint64_t s2 = tracker.BeginRefresh();
  tracker.NoteWatchEvent();
  tracker.RefreshApplied(s2);
  XCTAssertTrue(tracker.HasPendingWatchEvent(), @"event after BeginRefresh still triggers its watch refresh");

  // A failed refresh never calls RefreshApplied, so the timer still runs.
  (void)tracker.BeginRefresh();
  XCTAssertTrue(tracker.HasPendingWatchEvent());

  // Account switch drops earlier watch events.
  tracker.Reset();
  XCTAssertFalse(tracker.HasPendingWatchEvent());
}

@end
