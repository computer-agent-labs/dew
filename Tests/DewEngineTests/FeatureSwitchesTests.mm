// Dew's feature lists go after the ones CEF already wrote, never in their place (Sources/DewEngine/Internal/
// DewFeatureSwitches.h, DewEngineCore.mm OnBeforeCommandLineProcessing). On CEF 158 a replaced list turned Chromium's
// AperitifHelpers back on and no page loaded.
#import <XCTest/XCTest.h>

#include "DewFeatureSwitches.h"

using dew::FeatureListEntryName;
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

@end
