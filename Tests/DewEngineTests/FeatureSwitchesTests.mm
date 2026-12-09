// Dew's feature lists go after the ones CEF already wrote, never in their place (Sources/DewEngine/Internal/
// DewFeatureSwitches.h, DewEngineCore.mm OnBeforeCommandLineProcessing). On CEF 158 a replaced list turned Chromium's
// AperitifHelpers back on and no page loaded.
#import <XCTest/XCTest.h>

#include "DewFeatureSwitches.h"

using dew::FeatureListEntryName;
using dew::FedCmDisabledBlinkFeatures;
using dew::FedCmDisabledFeatures;
using dew::MergeFeatureList;

@interface FeatureSwitchesTests : XCTestCase
@end

@implementation FeatureSwitchesTests

// CEF 156's list (official engine) and Dew's own: CEF's come first and all stay; GlicActorUi, in both, once.
- (void)testCEFsDisabledFeaturesStayAndDewsFollow {
  const std::string merged =
      MergeFeatureList("GlicActorUi,AutofillActorMode,LensOverlay",
                       "MediaRouter,DialMediaRouteProvider,GlobalMediaControls,GlicActorUi,Glic,FedCm");
  XCTAssertEqual(merged,
                 "GlicActorUi,AutofillActorMode,LensOverlay,MediaRouter,DialMediaRouteProvider,GlobalMediaControls,Glic,"
                 "FedCm");
}

// CEF 158's AperitifHelpers survives Dew's list.
- (void)testAperitifHelpersStaysOff {
  const std::string merged = MergeFeatureList("AperitifHelpers,GlicActorUi", "MediaRouter,GlicActorUi");
  XCTAssertEqual(merged, "AperitifHelpers,GlicActorUi,MediaRouter");
}

// Nothing on the command line yet: Dew's list as it is.
- (void)testNoCEFListLeavesDewsList {
  XCTAssertEqual(MergeFeatureList("", "UserMediaElement,FedCm"), "UserMediaElement,FedCm");
  XCTAssertEqual(MergeFeatureList("", ""), "");
}

// A feature CEF turns off that Dew keeps on is left out of CEF's part only; Dew may still name it.
- (void)testDroppedFeatureLeavesCEFsList {
  XCTAssertEqual(MergeFeatureList("LensOverlay,KillOnInvalidNavigationHeaders", "FedCm", {"KillOnInvalidNavigationHeaders"}),
                 "LensOverlay,FedCm");
  XCTAssertEqual(MergeFeatureList("KillOnInvalidNavigationHeaders", "KillOnInvalidNavigationHeaders",
                                  {"KillOnInvalidNavigationHeaders"}),
                 "KillOnInvalidNavigationHeaders");
}

// Entries with parameters or trials count by their feature: the first one stays, whole.
- (void)testParametersAndTrialsCountByFeature {
  XCTAssertEqual(MergeFeatureList("DewExtensionLease:seconds/30", "DewExtensionLease:seconds/10,WebContentsDiscard"),
                 "DewExtensionLease:seconds/30,WebContentsDiscard");
  XCTAssertEqual(MergeFeatureList("Foo<Trial.Group", "*Foo,Bar"), "Foo<Trial.Group,Bar");
}

// Empty entries and spaces (",a,,b ," from a test's extra switches) don't make empty or doubled features.
- (void)testEmptyEntriesAndSpacesAreDropped {
  XCTAssertEqual(MergeFeatureList(" A ,,B", ",A, C ,"), "A,B,C");
}

- (void)testEntryNames {
  XCTAssertEqual(FeatureListEntryName("Name"), "Name");
  XCTAssertEqual(FeatureListEntryName(" Name:p/v"), "Name");
  XCTAssertEqual(FeatureListEntryName("XMLRustForNonXslt :k/v"), "XMLRustForNonXslt");
  XCTAssertEqual(FeatureListEntryName("Name.Group:p/v"), "Name");
  XCTAssertEqual(FeatureListEntryName("Name<Trial.Group:p/v"), "Name");
  XCTAssertEqual(FeatureListEntryName("*Name"), "Name");
  XCTAssertEqual(FeatureListEntryName(""), "");
  XCTAssertEqual(dew::DisabledFeatureListEntryName("XMLRustForNonXslt.Group"), "XMLRustForNonXslt.Group");
  XCTAssertEqual(dew::DisabledFeatureListEntryName("XMLRustForNonXslt<T"), "XMLRustForNonXslt");
  XCTAssertEqual(dew::DisabledFeatureListEntryName("XMLRustForNonXslt <T"), "XMLRustForNonXslt ");
  XCTAssertEqual(dew::DisabledFeatureListEntryName("*XMLRustForNonXslt.Group"), "XMLRustForNonXslt.Group");
  XCTAssertFalse(dew::DisabledFeatureListContains("XMLRustForNonXslt.Group", "XMLRustForNonXslt"));
  XCTAssertFalse(dew::DisabledFeatureListContains("XMLRustForNonXslt <T", "XMLRustForNonXslt"));
  XCTAssertTrue(dew::DisabledFeatureListContains("XMLRustForNonXslt<T", "XMLRustForNonXslt"));
  XCTAssertEqual(MergeFeatureList("XMLRustForNonXslt.Group", "XMLRustForNonXslt", {}, true),
                 "XMLRustForNonXslt.Group,XMLRustForNonXslt");
  XCTAssertEqual(MergeFeatureList("XMLRustForNonXslt <T", "XMLRustForNonXslt", {}, true),
                 "XMLRustForNonXslt <T,XMLRustForNonXslt");
  XCTAssertEqual(dew::MergeBlinkFeatureList("WebUSB.Group,WebUSB", "WebUSB,Other"), "WebUSB.Group,WebUSB,Other");
}

// FedCM: with patch 0055 FedCm itself is on and every FedCM feature beyond its core prompts is named off (a later
// Chromium default can't bring the omnibox chip, the ambient bubble or IdP registration in); without it FedCm is off on
// both sides. A feature named on a list is one Chromium turns off, so "on" means "not on the list".
static bool Lists(const std::string& list, const std::string& name) {
  size_t start = 0;
  while (start <= list.size()) {
    const size_t comma = list.find(',', start);
    if (FeatureListEntryName(std::string_view(list).substr(start, comma == std::string::npos ? std::string::npos : comma - start)) == name) {
      return true;
    }
    if (comma == std::string::npos) break;
    start = comma + 1;
  }
  return false;
}

- (void)testChromiumMemoryFeaturesUseTheInstalledEngineAndPhysicalMemory {
  constexpr uint64_t eightGiB = 8ULL << 30;
  const auto features = [&](int major, uint64_t memory, bool hasPatch = true) {
    return dew::AppendChromiumMemoryFeatures("", "", "", "", major, memory, hasPatch, {});
  };
  XCTAssertTrue(features(156, eightGiB).empty());
  XCTAssertFalse(Lists(features(158, eightGiB, false), "LowerPAMemoryLimitForNonMainRenderers"));
  const std::string low = features(158, eightGiB);
  XCTAssertTrue(Lists(low, "LowerPAMemoryLimitForNonMainRenderers"));
  XCTAssertTrue(Lists(low, "KillSpareRenderOnMemoryPressure"));
  XCTAssertNotEqual(low.find("BackForwardCacheSize:cache_size/2"), std::string::npos);
  XCTAssertNotEqual(low.find("BackForwardCacheTimeToLiveControl:time_to_live_seconds/120"), std::string::npos);
  XCTAssertNotEqual(low.find("BFCachePerformanceManagerPolicy:foreground_cache_size_on_moderate_pressure/1/"
                             "background_cache_size_on_moderate_pressure/1"), std::string::npos);
  for (uint64_t bytes : {uint64_t{0}, eightGiB + 1}) {
    XCTAssertEqual(features(158, bytes), "ANGLEPurgeableBufferPool,ANGLETrimMemoryOnIdle");
  }
}

- (void)testChromiumMemoryOptOutsAreIndependent {
  constexpr uint64_t eightGiB = 8ULL << 30;
  const auto features = [&](dew::ChromiumMemoryOptions options) {
    return dew::AppendChromiumMemoryFeatures("", "", "", "", 158, eightGiB, true, options);
  };
  const auto noAngle = features({.disableAngle = true});
  XCTAssertFalse(Lists(noAngle, "ANGLEPurgeableBufferPool"));
  XCTAssertFalse(Lists(noAngle, "ANGLETrimMemoryOnIdle"));
  XCTAssertTrue(Lists(noAngle, "LowerPAMemoryLimitForNonMainRenderers"));
  XCTAssertFalse(Lists(features({.disableSubframePA = true}), "LowerPAMemoryLimitForNonMainRenderers"));
  const auto noCache = features({.disableBackForwardCacheTuning = true, .evictHiddenBackForwardCache = true});
  XCTAssertFalse(Lists(noCache, "BackForwardCacheSize"));
  XCTAssertFalse(Lists(noCache, "BackForwardCacheTimeToLiveControl"));
  XCTAssertFalse(Lists(noCache, "BFCachePerformanceManagerPolicy"));
  XCTAssertTrue(Lists(noCache, "KillSpareRenderOnMemoryPressure"));
  XCTAssertFalse(Lists(features({.disableSpareRendererReclaim = true}), "KillSpareRenderOnMemoryPressure"));
  const auto evictHidden = features({.evictHiddenBackForwardCache = true});
  XCTAssertNotEqual(evictHidden.find("BFCachePerformanceManagerPolicy:foreground_cache_size_on_moderate_pressure/1/"
                                     "background_cache_size_on_moderate_pressure/0"), std::string::npos);
}

- (void)testChromiumMemoryFeaturesRespectEnableAndDisableOverrides {
  constexpr uint64_t eightGiB = 8ULL << 30;
  const auto features = dew::AppendChromiumMemoryFeatures(
      "BackForwardCacheSize:cache_size/4", "BackForwardCacheTimeToLiveControl:time_to_live_seconds/60",
      "LowerPAMemoryLimitForNonMainRenderers", "ANGLETrimMemoryOnIdle,*BFCachePerformanceManagerPolicy", 158,
      eightGiB, true, {});
  XCTAssertEqual(features, "BackForwardCacheSize:cache_size/4,ANGLEPurgeableBufferPool,KillSpareRenderOnMemoryPressure");
  const auto noCache =
      dew::AppendChromiumMemoryFeatures("", "", "BackForwardCache", "", 158, eightGiB, true, {});
  XCTAssertFalse(Lists(noCache, "BackForwardCacheSize"));
  XCTAssertFalse(Lists(noCache, "BackForwardCacheTimeToLiveControl"));
  XCTAssertFalse(Lists(noCache, "BFCachePerformanceManagerPolicy"));
}

- (void)testFedCmOnlyWithPatch0055AndItsExtrasStayOff {
  XCTAssertTrue(Lists(FedCmDisabledFeatures(false), "FedCm"));
  XCTAssertTrue(Lists(FedCmDisabledBlinkFeatures(false), "FedCm"));
  XCTAssertFalse(Lists(FedCmDisabledFeatures(true), "FedCm"));
  XCTAssertFalse(Lists(FedCmDisabledBlinkFeatures(true), "FedCm"));
  for (const char* extra : {"FedCmAmbientUI", "FedCmAmbientBubble", "FedCmIdPRegistration", "FedCmDelegation", "FedCmAutofill",
                            "FedCmLightweightMode", "FedCmNavigationInterception", "FedCmEmbedderInitiatedLogin",
                            "SegmentationPlatformFedCmUser"}) {
    XCTAssertTrue(Lists(FedCmDisabledFeatures(true), extra), @"%s", extra);
  }
  XCTAssertTrue(Lists(FedCmDisabledBlinkFeatures(true), "FedCmIdPRegistration"));
  // Merged after CEF's list, FedCM's extras stay and FedCm doesn't come back.
  const std::string merged = MergeFeatureList("GlicActorUi,LensOverlay", "Glic," + FedCmDisabledFeatures(true));
  XCTAssertTrue(Lists(merged, "FedCmAmbientUI"));
  XCTAssertFalse(Lists(merged, "FedCm"));
}

- (void)testCallerHeapGrowthAndResizeFlagsGuard158PerfDefaults {
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--heap-growing-percent=10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--expose-gc,--heap_growing_percent=20"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--no-lazy -heap-growing-percent 15"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--expose-gc,--max-old-space-size=4096"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag(""));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent:V8FlagParam/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap-growing-percent:V8FlagParam/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent=10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap-growing-percent=10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent=10",
                                                 "V8Flag_heap_growing_percent=10.Group"));
  // gin emits `--no-heap_growing_percent=10` for disabled `V8Flag_heap_growing_percent=10`, and V8 writes 10 before
  // reporting the negated-int error; `*V8Flag_...` selects OVERRIDE_USE_DEFAULT and emits nothing.
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent=10", "V8Flag_heap_growing_percent=10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent=10", "*V8Flag_heap_growing_percent=10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag-heap-growing-percent=10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag-expose-gc<T", "", "", "T/G", "T.G:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent_extra"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_custom:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_custom:foo/1/heap-growing-percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent:V8FlagParam/10",
                                                  "V8Flag_heap_growing_percent"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_custom:foo/heap_growing_percent"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("OtherFeature:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G", "T.G:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T.G", "", "", "*T/G/", "T.G:heap-growing-percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T.Other", "", "", "T/G", "T.G:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc:heap%5Fgrowing%5Fpercent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G.1", "T.G%2E1:heap%5Fgrowing%5Fpercent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G%2E1", "T.G%252E1:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G%20One", "T.G%20One:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G One", "T.G%20One:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G%C2%A0One", "T.G%C2%A0One:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/ G", "T.G:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc :heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G-1", "T.G%2D1:heap_growing_percent/10"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("GpuInitOptimization<T.G:heap_growing_percent/10,V8Flag_expose_gc<T"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature(
      "V8Flag_expose_gc<StudyGpuPersistentCacheMetadata,GpuPersistentCacheMetadata:preload_count/50", "", "", "",
      "StudyGpuPersistentCacheMetadata.GroupGpuPersistentCacheMetadata:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("GpuInitOptimization<T.G:heap_growing_percent/10,V8Flag_expose_gc<T",
                                                  "", "", "T/Other"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_heap_growing_percent.G:V8FlagParam/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("*V8Flag_heap_growing_percent"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature(
      MergeFeatureList("V8Flag_expose_gc", "V8Flag_expose_gc:heap_growing_percent/10")));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/G.1", "T.G.1:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "T/Other", "T.G:heap_growing_percent/10"));

  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_sqrt-allocation-limits", "sqrt_allocation_limits", true));
  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_sqrt-allocation-limits=0", "sqrt_allocation_limits", false));
  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_no-sqrt-allocation-limits", "sqrt_allocation_limits", false));
  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_no_sqrt_allocation_limits", "sqrt_allocation_limits", false));
  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_nosqrt_allocation_limits", "sqrt_allocation_limits", false));
  XCTAssertTrue(dew::HasV8FlagFeatureOverride("V8Flag_nosqrt-allocation-limits", "sqrt_allocation_limits", false));
  XCTAssertFalse(dew::HasV8FlagFeatureOverride("V8Flag_no--sqrt-allocation-limits", "sqrt_allocation_limits", false));
  XCTAssertFalse(dew::HasV8FlagFeatureOverride("V8Flag_no-sqrt-allocation-limits", "sqrt_allocation_limits", true));
  XCTAssertFalse(dew::HasV8FlagFeatureOverride("*V8Flag_sqrt-allocation-limits", "sqrt_allocation_limits", false));
  XCTAssertFalse(dew::HasV8FlagFeatureOverride("V8Flag-sqrt-allocation-limits", "sqrt_allocation_limits", true));
  XCTAssertTrue(dew::HasV8FlagFeatureSetting("V8Flag_expose_gc:sqrt-allocation-limits/false",
                                            "sqrt_allocation_limits", true));
  XCTAssertTrue(dew::HasV8FlagFeatureSetting("V8Flag_expose_gc:nosqrt_allocation_limits/1",
                                            "sqrt_allocation_limits", true));
  XCTAssertTrue(dew::HasV8FlagFeatureSetting("V8Flag_no-sqrt-allocation-limits", "sqrt_allocation_limits", true));
  XCTAssertTrue(dew::HasV8FlagFeatureSetting("V8Flag_nosqrt_allocation_limits", "sqrt_allocation_limits", true));
  XCTAssertFalse(dew::HasV8FlagFeatureSetting("V8Flag_no--sqrt-allocation-limits", "sqrt_allocation_limits", true));
  XCTAssertFalse(dew::HasV8FlagFeatureSetting("V8Flag_no-sqrt-allocation-limits", "sqrt_allocation_limits", true,
                                             "V8Flag_no-sqrt-allocation-limits"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable_gc_schedule=1"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule=false"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule=false --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule=false,--no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --no-predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("Bad::x,V8Flag_expose_gc:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("Bad:orphan,V8Flag_expose_gc:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T2", "", "", "T1/G1/T2/G2",
                                                  "T1.G1:orphan,T2.G2:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("F1<T1.G1:b/2,V8Flag_expose_gc:heap_growing_percent/10", "", "",
                                                  "T1/G1", "T1.G1:a/1"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc:heap_growing_percent/10/dangling"));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8StringFlags.begin(), dew::detail::kV8StringFlags.end()));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8FloatFlags.begin(), dew::detail::kV8FloatFlags.end()));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8IntFlags.begin(), dew::detail::kV8IntFlags.end()));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8Uint32Flags.begin(), dew::detail::kV8Uint32Flags.end()));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8Uint64Flags.begin(), dew::detail::kV8Uint64Flags.end()));
  XCTAssertTrue(std::is_sorted(dew::detail::kV8BoolFlags.begin(), dew::detail::kV8BoolFlags.end()));
  XCTAssertTrue(std::binary_search(dew::detail::kV8BoolFlags.begin(), dew::detail::kV8BoolFlags.end(),
                                   std::string_view("js_import_bytes")));
  XCTAssertTrue(std::binary_search(dew::detail::kV8BoolFlags.begin(), dew::detail::kV8BoolFlags.end(),
                                   std::string_view("opt")));
  XCTAssertTrue(std::binary_search(dew::detail::kV8IntFlags.begin(), dew::detail::kV8IntFlags.end(),
                                   std::string_view("heap_growing_percent")));
  XCTAssertFalse(std::binary_search(dew::detail::kV8BoolFlags.begin(), dew::detail::kV8BoolFlags.end(),
                                    std::string_view("riscv_debug")));
  {
    std::set<std::string_view> seenV8Flags;
    auto checkDisjoint = [&](const auto& arr) {
      for (std::string_view name : arr) {
        XCTAssertTrue(seenV8Flags.insert(name).second);
      }
    };
    checkDisjoint(dew::detail::kV8StringFlags);
    checkDisjoint(dew::detail::kV8FloatFlags);
    checkDisjoint(dew::detail::kV8IntFlags);
    checkDisjoint(dew::detail::kV8Uint32Flags);
    checkDisjoint(dew::detail::kV8Uint64Flags);
    checkDisjoint(dew::detail::kV8BoolFlags);
  }
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--js-import-bytes --heap-growing-percent=25"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--riscv-debug --heap-growing-percent=25"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--heap-growing-percent=25junk"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--no-heap-growing-percent=30"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--heap-growing-percent=junk"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--heap-growing-percent=0"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--heap-growing-percent=25 --heap-growing-percent=junk"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--min-inlining-frequency=inf --heap-growing-percent=25"));
  XCTAssertFalse(dew::AnalyzeV8HeapFlags("V8Flag_heap_growing_percent").hasHeapGrowingPercent);
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("V8Flag_heap_growing_percent:V8FlagParam/25").hasHeapGrowingPercent);
  XCTAssertFalse(dew::AnalyzeV8HeapFlags("V8Flag_heap_growing_percent:A_first/1/V8FlagParam/25").hasHeapGrowingPercent);
  XCTAssertFalse(dew::AnalyzeV8HeapFlags("V8Flag_predictable_gc_schedule", "", "", "", "",
                                        "--no-predictable-gc-schedule")
                     .hasHeapGrowingPercent);
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("V8Flag_expose_gc:heap_growing_percent/10", "", "", "", "",
                                       "--no-predictable-gc-schedule")
                    .hasHeapGrowingPercent);
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --logfile --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--logfile --predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --max-old-space-size --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --max-old-space-size 4096 --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --expose-gc --no-predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --expose-gc=1 --no-predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --not-a-real-v8-flag --no-predictable-gc-schedule"));
  XCTAssertTrue(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --stack-trace-limit=10.5 --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --stack-trace-limit=10 --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFlag("--predictable-gc-schedule --min-inlining-frequency=0.25 --no-predictable-gc-schedule"));
  XCTAssertFalse(dew::AnalyzeV8HeapFlags("V8Flag_predictable-gc-schedule", "V8Flag_predictable_gc_schedule")
                     .hasHeapGrowingPercent);
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("V8Flag_predictable_gc_schedule", "V8Flag_predictable-gc-schedule")
                    .hasHeapGrowingPercent);
  XCTAssertFalse(dew::AnalyzeV8HeapFlags("V8Flag_expose_gc<T.G:heap_growing_percent/10", "", "", "*T/G")
                     .hasHeapGrowingPercent);
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("V8Flag_expose_gc<T.G", "", "", "*T/G", "T.G:heap_growing_percent/10")
                    .hasHeapGrowingPercent);
  XCTAssertTrue(dew::HasHeapGrowingPercentFeature("V8Flag_expose_gc<T", "", "", "Empty/G/T/G",
                                                 "Empty.G:,T.G:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("F<T.A:k/1,G<T.B:k/1,V8Flag_expose_gc:heap_growing_percent/10"));
  XCTAssertFalse(dew::HasHeapGrowingPercentFeature("G<T.B:k/1,V8Flag_expose_gc:heap_growing_percent/10", "", "", "T/A"));
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("", "V8Flag_sqrt-allocation-limits", "", "", "", "").hasSqrtOverride);
  XCTAssertTrue(dew::AnalyzeV8HeapFlags("", "", "", "", "", "--no-sqrt-allocation-limits").hasSqrtOverride);

  const std::vector<const char*> sample158 = {
      "V8Flag_sqrt_allocation_limits:sqrt_allocation_limits_factor/80",
      "OnlyUseWindowResizeHelperOnResize",
      "GpuInitOptimization",
  };
  const std::string withStarAsync =
      dew::Append158PerfFeatures("", "", "*AsyncLiveResize", "", "", "", "", sample158);
  XCTAssertTrue(dew::FeatureListContains(withStarAsync, "OnlyUseWindowResizeHelperOnResize"));
  const std::string withStarThenPlainAsync =
      dew::Append158PerfFeatures("", "", "*AsyncLiveResize,AsyncLiveResize", "", "", "", "", sample158);
  XCTAssertTrue(dew::FeatureListContains(withStarThenPlainAsync, "OnlyUseWindowResizeHelperOnResize"));
  const std::string withDisabledAsync =
      dew::Append158PerfFeatures("", "", "AsyncLiveResize", "", "", "", "", sample158);
  XCTAssertFalse(dew::FeatureListContains(withDisabledAsync, "OnlyUseWindowResizeHelperOnResize"));
  const std::string withBareHeapFlag =
      dew::Append158PerfFeatures("V8Flag_heap_growing_percent", "", "", "", "", "", "", sample158);
  XCTAssertTrue(dew::FeatureListContains(withBareHeapFlag, "V8Flag_sqrt_allocation_limits"));
  const std::string withImportBytesHeap =
      dew::Append158PerfFeatures("", "", "", "", "", "", "--js-import-bytes --heap-growing-percent=25", sample158);
  XCTAssertFalse(dew::FeatureListContains(withImportBytesHeap, "V8Flag_sqrt_allocation_limits"));
  const std::string withRiscvHeap =
      dew::Append158PerfFeatures("", "", "", "", "", "", "--riscv-debug --heap-growing-percent=25", sample158);
  XCTAssertTrue(dew::FeatureListContains(withRiscvHeap, "V8Flag_sqrt_allocation_limits"));
  // Explicit caller allocation factor via V8Flag_* param or --js-flags is preserved while unset factors keep defaults.
  const std::vector<const char*> fullSqrtSample = {
      "V8Flag_sqrt_allocation_limits:sqrt_allocation_limits_factor/80/sqrt_allocation_limits_slow_factor/80/sqrt_allocation_limits_minimal_factor/20/sqrt_allocation_limits_min_growing_factor/1.1/sqrt_allocation_limits_max_growing_factor/4",
  };
  const std::string withExplicitFactorParam = dew::Append158PerfFeatures(
      "V8Flag_expose_gc:sqrt_allocation_limits_factor/41", "", "", "", "", "", "", fullSqrtSample);
  XCTAssertTrue(dew::FeatureListContains(withExplicitFactorParam, "V8Flag_sqrt_allocation_limits"));
  XCTAssertTrue(withExplicitFactorParam.find("sqrt_allocation_limits_factor/80") == std::string::npos);
  XCTAssertTrue(withExplicitFactorParam.find("sqrt_allocation_limits_slow_factor/80") != std::string::npos);
  const std::string withAllExplicitFactors = dew::Append158PerfFeatures(
      "", "", "", "", "", "",
      "--sqrt-allocation-limits-factor=41 --sqrt-allocation-limits-slow-factor=50 --sqrt-allocation-limits-minimal-factor=15 --sqrt-allocation-limits-min-growing-factor=1.2 --sqrt-allocation-limits-max-growing-factor=3",
      fullSqrtSample);
  XCTAssertEqual(withAllExplicitFactors, std::string("V8Flag_sqrt_allocation_limits"));

  XCTAssertTrue(dew::ShouldEnable158PerfFeature("V8Flag_sqrt_allocation_limits", false, false));
  XCTAssertFalse(dew::ShouldEnable158PerfFeature("V8Flag_sqrt_allocation_limits", true, false));
  XCTAssertTrue(dew::ShouldEnable158PerfFeature("OnlyUseWindowResizeHelperOnResize", false, false));
  XCTAssertFalse(dew::ShouldEnable158PerfFeature("OnlyUseWindowResizeHelperOnResize", false, true));
  XCTAssertTrue(dew::ShouldEnable158PerfFeature("GpuInitOptimization", true, true));

  // Pre-158 compatibility guard: starring either zstd feature in --disable-features OR --enable-features skips BOTH so
  // Chromium 156's off default stays paired and never enables compression with decompression left off.
  XCTAssertTrue(dew::ShouldSkip157CompatFeature("HttpCacheZstdCompression", "", "", "", "*HttpCacheZstdCompression"));
  XCTAssertTrue(dew::ShouldSkip157CompatFeature("HttpCacheZstdDecompression", "", "", "", "*HttpCacheZstdCompression"));
  XCTAssertTrue(dew::ShouldSkip157CompatFeature("HttpCacheZstdCompression", "", "", "*HttpCacheZstdDecompression", ""));
  XCTAssertTrue(dew::ShouldSkip157CompatFeature("HttpCacheZstdCompression", "", "*HttpCacheZstdDecompression", "", ""));
  XCTAssertTrue(dew::ShouldSkip157CompatFeature("HttpCacheZstdDecompression", "*HttpCacheZstdCompression", "", "", ""));
  XCTAssertFalse(dew::ShouldSkip157CompatFeature("HttpCacheZstdCompression", "", "", "", ""));

  // Chromium 158 perf defaults: starring either zstd feature in --enable-features skips BOTH too.
  const std::vector<const char*> zstd158Sample = {"HttpCacheZstdCompression", "HttpCacheZstdDecompression"};
  const std::string zstd158StarEnable =
      dew::Append158PerfFeatures("*HttpCacheZstdDecompression", "", "", "", "", "", "", zstd158Sample);
  XCTAssertFalse(dew::FeatureListContains(zstd158StarEnable, "HttpCacheZstdCompression"));

  // Zstd pairing resolves both final feature lists and version defaults: disabling either feature disables both, and
  // enabling compression while decompression stays off (e.g. starred enable entry on 156/158) disables both.
  auto finalZstdDisabled = [](std::string_view cefDisabled, std::string disabled,
                              std::string_view mergedEnabled = "", bool zstdDefaultOn = false) {
    disabled = dew::ApplyZstdDisablePairing(std::move(disabled), cefDisabled);
    return dew::EnforceZstdDisablePairing(
        dew::MergeFeatureList(cefDisabled, disabled, {"KillOnInvalidNavigationHeaders"}, /*isDisableList=*/true),
        mergedEnabled, zstdDefaultOn);
  };
  const std::string zstdCefStarWins = finalZstdDisabled("*HttpCacheZstdCompression", "HttpCacheZstdCompression");
  XCTAssertFalse(dew::DisabledFeatureListContains(zstdCefStarWins, "HttpCacheZstdDecompression"));
  const std::string zstdCefDisablesComp = finalZstdDisabled("HttpCacheZstdCompression", "");
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdCefDisablesComp, "HttpCacheZstdDecompression"),
                 dew::FeatureOverrideState::kDisabled);
  const std::string zstdExtraDisablesDecomp = finalZstdDisabled("", "HttpCacheZstdDecompression");
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdExtraDisablesDecomp, "HttpCacheZstdCompression"),
                 dew::FeatureOverrideState::kDisabled);
  const std::string zstdStarOnly = finalZstdDisabled("", "*HttpCacheZstdCompression");
  XCTAssertFalse(dew::DisabledFeatureListContains(zstdStarOnly, "HttpCacheZstdDecompression"));
  const std::string zstdStarredDecompInCef =
      finalZstdDisabled("*HttpCacheZstdDecompression", "HttpCacheZstdCompression");
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdStarredDecompInCef, "HttpCacheZstdCompression"),
                 dew::FeatureOverrideState::kDisabled);
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdStarredDecompInCef, "HttpCacheZstdDecompression"),
                 dew::FeatureOverrideState::kDisabled);
  const std::string zstdStarredCompInExtra =
      finalZstdDisabled("", "HttpCacheZstdDecompression,*HttpCacheZstdCompression");
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdStarredCompInExtra, "HttpCacheZstdDecompression"),
                 dew::FeatureOverrideState::kDisabled);
  XCTAssertEqual(dew::EffectiveFeatureOverride("", zstdStarredCompInExtra, "HttpCacheZstdCompression"),
                 dew::FeatureOverrideState::kDisabled);
  const std::string zstdStarredEnableDecompWithComp =
      finalZstdDisabled("", "", "*HttpCacheZstdDecompression,HttpCacheZstdCompression", /*zstdDefaultOn=*/false);
  XCTAssertEqual(dew::EffectiveFeatureOverride("*HttpCacheZstdDecompression,HttpCacheZstdCompression",
                                              zstdStarredEnableDecompWithComp, "HttpCacheZstdCompression"),
                 dew::FeatureOverrideState::kDisabled);
  XCTAssertEqual(dew::EffectiveFeatureOverride("*HttpCacheZstdDecompression,HttpCacheZstdCompression",
                                              zstdStarredEnableDecompWithComp, "HttpCacheZstdDecompression"),
                 dew::FeatureOverrideState::kDisabled);
}

- (void)testCompatibilityDisabledFeaturesBoundXmlRollbackToChromium158 {
  auto contains = [](const std::vector<const char*>& list, std::string_view name) {
    return std::any_of(list.begin(), list.end(), [&](const char* item) { return std::string_view(item) == name; });
  };
  XCTAssertTrue(dew::Chromium158CompatibilityDisabledFeatures(156).empty());
  const auto m158 = dew::Chromium158CompatibilityDisabledFeatures(158);
  XCTAssertTrue(contains(m158, "XMLRustForNonXslt"));
  XCTAssertTrue(contains(m158, "ConversionMeasurement"));
  XCTAssertTrue(contains(m158, "FencedFrames"));
  XCTAssertTrue(contains(m158, "BrowsingTopics"));
  const auto m159 = dew::Chromium158CompatibilityDisabledFeatures(159);
  XCTAssertFalse(contains(m159, "XMLRustForNonXslt"));
  XCTAssertTrue(contains(m159, "ConversionMeasurement"));
  XCTAssertTrue(contains(m159, "FencedFrames"));
  XCTAssertTrue(contains(m159, "BrowsingTopics"));
}

@end
