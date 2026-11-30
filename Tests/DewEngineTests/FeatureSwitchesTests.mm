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
  XCTAssertEqual(FeatureListEntryName("Name<Trial.Group:p/v"), "Name");
  XCTAssertEqual(FeatureListEntryName("*Name"), "Name");
  XCTAssertEqual(FeatureListEntryName(""), "");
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

@end
