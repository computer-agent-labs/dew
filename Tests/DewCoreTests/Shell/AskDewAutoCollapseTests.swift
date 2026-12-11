import XCTest
@testable import DewCore

@MainActor
final class AskDewAutoCollapseTests: ShellTestCase {
  // MARK: - Core collapse decisions

  func testStaysOpenWhenDisabledAndReanchorsForLaterEnable() {
    let ws = UUID(), pageA = UUID(), pageB = UUID(), pageC = UUID()
    var rule = AskDewAutoCollapse()
    rule.anchor(on: .init(workspaceID: ws, pageID: pageA))

    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: true, enabled: false, heldOpen: false),
                   .none)
    XCTAssertEqual(rule.openedOn, .init(workspaceID: ws, pageID: pageB), "re-anchored while off")

    // Enabling the setting on page B doesn't collapse immediately on page B.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .none)
    // Switching away to page C collapses.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageC), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)
    XCTAssertNil(rule.openedOn)
  }

  func testCollapsesOnPageSwitchNewPageLastPageClosedAndWorkspaceSwitch() {
    let ws1 = UUID(), ws2 = UUID(), pageA = UUID(), pageB = UUID(), newPage = UUID()
    var rule = AskDewAutoCollapse()

    // Page A -> Page B
    rule.anchor(on: .init(workspaceID: ws1, pageID: pageA))
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws1, pageID: pageB), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)

    // Empty workspace -> New Page
    rule.anchor(on: .init(workspaceID: ws1, pageID: nil))
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws1, pageID: newPage), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)

    // Page -> empty workspace (closing last page or leaving favorite into empty workspace)
    rule.anchor(on: .init(workspaceID: ws1, pageID: pageA))
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws1, pageID: nil), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)

    // Empty workspace 1 -> empty workspace 2
    rule.anchor(on: .init(workspaceID: ws1, pageID: nil))
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws2, pageID: nil), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)
  }

  func testSamePageAndNonAssistantPanelStayUntouched() {
    let ws = UUID(), pageA = UUID(), pageB = UUID()
    var rule = AskDewAutoCollapse()
    rule.anchor(on: .init(workspaceID: ws, pageID: pageA))

    // Re-click, reload, same-tab navigation, favoriting/unfavoriting in place: same context.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageA), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .none)
    XCTAssertEqual(rule.openedOn, .init(workspaceID: ws, pageID: pageA))

    // Another side view or closed panel: clears anchor and never asks to collapse.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: false, enabled: true, heldOpen: false),
                   .none)
    XCTAssertNil(rule.openedOn)
  }

  func testHeldOpenReanchorsAndCollapsesOnceHoldEnds() {
    let ws = UUID(), pageA = UUID(), pageB = UUID(), pageC = UUID()
    var rule = AskDewAutoCollapse()
    rule.anchor(on: .init(workspaceID: ws, pageID: pageA))

    // Dew Agent tool call, voice recording, Set Up with Dew, onboarding or hint automation holds open.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: true, enabled: true, heldOpen: true),
                   .none)
    XCTAssertEqual(rule.openedOn, .init(workspaceID: ws, pageID: pageB))

    // After the hold ends, staying on page B keeps it open; switching to page C collapses.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .none)
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageC), panelOnAssistant: true, enabled: true, heldOpen: false),
                   .collapsePanel)
  }

  func testExtensionSidePanelCoveringAskDewCollapsesReturnOnPageSwitch() {
    let ws = UUID(), pageA = UUID(), pageB = UUID()
    var rule = AskDewAutoCollapse()
    rule.anchor(on: .init(workspaceID: ws, pageID: pageA))

    // Still on page A while an extension side panel covers Ask Dew: keeps return intact.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageA), panelOnAssistant: false,
                                 extensionReturnsToAssistant: true, enabled: true, heldOpen: false),
                   .none)
    // Switching to page B drops the assistant return so hiding the extension side panel closes instead of reopening Ask Dew.
    XCTAssertEqual(rule.evaluate(context: .init(workspaceID: ws, pageID: pageB), panelOnAssistant: false,
                                 extensionReturnsToAssistant: true, enabled: true, heldOpen: false),
                   .collapseExtensionReturn)
    XCTAssertNil(rule.openedOn)
  }

  func testRightPanelCollapseAssistantReturnOnlyAffectsAssistant() {
    let panel = RightPanelState(defaults: testDefaults, scheduler: scheduler)

    // Ask Dew open -> extension side panel takes over -> collapseAssistantReturn -> hiding closes instead of reopening.
    panel.sideViewType = .assistant
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    panel.showExtensionSidePanel("ext-1")
    XCTAssertTrue(panel.extensionReturnsToAssistant)
    panel.collapseAssistantReturn()
    XCTAssertFalse(panel.extensionReturnsToAssistant)
    panel.hideExtensionSidePanel()
    XCTAssertFalse(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .assistant)

    // Non-assistant return (Downloads) is unaffected by collapseAssistantReturn.
    panel.sideViewType = .downloadManager
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    panel.showExtensionSidePanel("ext-2")
    XCTAssertFalse(panel.extensionReturnsToAssistant)
    panel.collapseAssistantReturn()
    panel.hideExtensionSidePanel()
    XCTAssertTrue(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .downloadManager)
  }

  // MARK: - Settings integration

  func testSettingSearchLazySearchAndSyncPlumbing() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())

    XCTAssertEqual(DewSettings.setting("auto-collapse-ask-dew")?.get(env), "false")
    XCTAssertEqual(try DewSettings.set("auto-collapse-ask-dew", to: "on", env: env), "true")
    XCTAssertTrue(context.boolPreference(.autoCollapseAskDew))
    XCTAssertEqual(try DewSettings.set("auto-collapse-ask-dew", to: "off", env: env), "false")
    XCTAssertFalse(context.boolPreference(.autoCollapseAskDew))

    XCTAssertTrue(DewSettings.syncs("auto-collapse-ask-dew"))
    XCTAssertTrue(LiveSyncRecords.syncedSwitches.contains(.autoCollapseAskDew))
    XCTAssertEqual(DewSettings.helpAccess("auto-collapse-ask-dew"), .card)
    XCTAssertTrue(UIAnchors.isPointable("settings.auto-collapse-ask-dew"))
    XCTAssertEqual(UIAnchors.describe("settings.auto-collapse-ask-dew"),
                   "Auto-collapse Ask Dew, in Settings › AI (with AI and Ask Dew on).")

    let entries = SettingsSearch.entries()
    let entry = try XCTUnwrap(entries.first { $0.anchor == "settings.auto-collapse-ask-dew" })
    XCTAssertEqual(entry.label, "Auto-collapse Ask Dew")
    XCTAssertEqual(entry.path, "AI › Dew Agent")
    XCTAssertEqual(entry.revealedBy, "settings.\(AIFeature.chat.settingKey)")
    XCTAssertNil(SettingsSearch.liveControl(entry), "revealed by Ask Dew, so search leads to its row")
    XCTAssertEqual(SettingsSearch.search("auto collapse", in: entries).first?.anchor, "settings.auto-collapse-ask-dew")
    XCTAssertEqual(SettingsSearch.search("collapse sidebar", in: entries).first?.anchor, "settings.auto-collapse-ask-dew")

    // Falls back to Ask Dew / Use AI when hidden.
    _ = try DewSettings.set("ai", to: "false", env: env)
    XCTAssertEqual(SettingsSearch.landing(entry, in: entries, env: env).last?.anchor, "settings.ai")

    // Lazy Search offers a direct toggle when the query names the direction.
    let lazy = LazySearchSettings.rows(for: "auto collapse ask dew on", env: env)
    XCTAssertEqual(lazy.first?.key, "auto-collapse-ask-dew")
    XCTAssertEqual(lazy.first?.target, "true")
    XCTAssertEqual(lazy.first?.verb, "Turn on")
  }
}
