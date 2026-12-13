#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

// `fedcm`: FedCM with Chromium patch 0055, its prompts drawn as Chromium's bubble in Dew's windows
// and its IdP pop-up made by Chromium. The fixture IdP (FixtureServer's /fedcm/…, on the alt origin) has one made-up
// account. The suite drives Chromium's own dialog code through the page's DevTools FedCm domain (dialogShown,
// selectAccount, clickDialogButton, openUrl, dismissDialog), so each row runs the views a person would press. Every
// row also proves the browser process lived through it: before 0055, button mode's first dialog crashed it. Runs in
// the background as the other suites do; that the bubble shows on screen, in place, is E2E `ui/fedcm`'s (in front).

/// FedCm.* events on the relying party's page, in order.
@MainActor
final class FedCMEvents {
  var seen: [(method: String, params: [String: Any])] = []
  var dialogs: [(id: String, type: String)] {
    seen.compactMap { e in
      guard e.method == "FedCm.dialogShown", let id = e.params["dialogId"] as? String else { return nil }
      return (id, e.params["dialogType"] as? String ?? "")
    }
  }
}

extension SelfTestRunner {
  func suiteFedCM() async {
    guard engine.supportsSignInPrompts else {
      envBlocked("fedcm", "engine without Chromium patch 0055 (FedCM stays off there)")
      return
    }
    guard let server = harness.fixtures else {
      envBlocked("fedcm", "no fixture server")
      return
    }
    let idpOrigin = altFixtures.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    // The IdP's own pages, top level: their Set-Login headers are what set the browser's sign-in status for it.
    let idp = harness.newTab(url: altFixture("fedcm/logout"), select: false)
    _ = await waitLoaded(idp.handle)
    func idpPage(_ path: String) async {
      idp.handle.load(altFixture(path))
      _ = await waitLoaded(idp.handle)
    }
    func mode(_ query: String) async {
      idp.handle.load(altFixture("fedcm/__mode?" + query))
      _ = await waitLoaded(idp.handle)
    }
    let t = await openTab(fixture("fedcm-rp.html?idp=" + (idpOrigin.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")))
    let events = FedCMEvents()
    let observer = t.handle.observeDevToolsEvents { method, params in
      if method.hasPrefix("FedCm.") { events.seen.append((method, params)) }
    }
    func cdp(_ method: String, _ params: [String: any Sendable] = [:]) async -> String {
      do { return try await t.handle.devToolsMethod(method, params: params) } catch { return "ERROR: \(error)" }
    }
    let enabled = await cdp("FedCm.enable", ["disableRejectionDelay": true])
    if enabled.hasPrefix("ERROR") {
      check("fedcm-devtools", false, enabled)
      return
    }
    // A request; the result is read with `result()`.
    func ask(_ mode: String, mediation: String = "optional") async {
      events.seen.removeAll()
      _ = await cdp("FedCm.resetCooldown")
      _ = await eval(t.handle, "runFedCm('\(mode)', '\(mediation)'); true", gesture: mode == "active")
    }
    func dialog(_ type: String, timeout: TimeInterval = 8) async -> String? {
      _ = await waitUntil(timeout) { events.dialogs.contains { $0.type == type } }
      return events.dialogs.last { $0.type == type }?.id
    }
    func result(timeout: TimeInterval = 8) async -> String {
      _ = await evalWait(t.handle, "window.fedcmResult !== 'pending'", equals: "true", timeout: timeout)
      return await eval(t.handle, "window.fedcmResult") ?? "nil"
    }
    // Chromium's FedCM bubble: a views widget window about 375 points wide (the modal would be wider and centered; before
    // 0055 it never got that far). Shown or not: Chromium shows it only once the tab can show modal UI, which a run in
    // the background on another desktop may not allow; E2E `ui/fedcm` checks it on screen, in front.
    func bubble() -> NSWindow? {
      NSApp.windows.first { $0.className.contains("NativeWidget") && $0.frame.width >= 300 && $0.frame.width <= 460 && $0.frame.height >= 120 }
    }
    func bubbleState() -> String {
      bubble().map { "bubble \(Int($0.frame.width))x\(Int($0.frame.height)) visible=\($0.isVisible) alpha=\($0.alphaValue)" } ?? "no bubble"
    }
    func seen() -> String { events.seen.map { "\($0.method)(\($0.params["dialogType"] as? String ?? ""))" }.joined(separator: ",") }

    // Passive (One Tap): the account chooser as Chromium's bubble; choosing the account gives the site its token (the
    // first time through the disclosure, a new account here).
    await mode("reset=1&error=0&loginDelay=300")
    await idpPage("fedcm/signin")
    await ask("passive")
    var id = await dialog("AccountChooser")
    _ = await waitUntil(3) { bubble() != nil }
    let passiveBubble = bubble()
    if passiveBubble?.isVisible == true { captureWithChildren("passive-bubble") }
    check("fedcm-passive-bubble", id != nil && passiveBubble != nil, "events=\(seen()) \(bubbleState())")
    if let id { _ = await cdp("FedCm.selectAccount", ["dialogId": id, "accountIndex": 0]) }
    let first = await result()
    check("fedcm-select-account-token", first == "\"token:fixture-token\"", "result=\(first) events=\(seen())")

    // A returning account (approved for this site) still gets the chooser: Chromium's auto re-authentication needs the
    // password manager's auto sign-in, which Dew turns off in every profile (`credentials_enable_autosignin`), so
    // its "Signing you in as …" notice never shows in Dew.
    await ask("passive")
    let returning = await dialog("AccountChooser")
    if let returning { _ = await cdp("FedCm.selectAccount", ["dialogId": returning, "accountIndex": 0]) }
    let again = await result(timeout: 12)
    check("fedcm-returning-account-no-auto-reauthn",
          returning != nil && !events.dialogs.contains { $0.type == "AutoReauthn" } && again == "\"token:fixture-token\"",
          "result=\(again) events=\(seen())")

    // Button mode (a click on a sign-in button): Chromium's modal (loading, then the chooser) is the bubble in Dew. This
    // is the request that crashed the browser before 0055.
    await ask("active", mediation: "required")
    id = await dialog("AccountChooser")
    _ = await waitUntil(3) { bubble() != nil }
    let activeBubble = bubble()
    if activeBubble?.isVisible == true { captureWithChildren("active-bubble") }
    check("fedcm-active-bubble", id != nil && activeBubble != nil, "events=\(seen()) \(bubbleState())")
    if let id { _ = await cdp("FedCm.dismissDialog", ["dialogId": id, "triggerCooldown": false]) }
    _ = await result()

    // The privacy policy link (a new account sees it): opened through the page's own OpenURL, as a page Dew opens (Dew's
    // open path: a child of the page, the harness's childOpens), not a browser Chromium makes (none adopted as unparented).
    await mode("reset=1")
    let privacyBefore = server.requests("/fedcm/privacy")
    let (childrenBefore, unparentedBefore) = (harness.childOpens.count, harness.unparented.count)
    await ask("active", mediation: "required")
    id = await dialog("AccountChooser")
    if let id {
      _ = await cdp("FedCm.openUrl", ["dialogId": id, "accountIndex": 0, "accountUrlType": "PrivacyPolicy"])
    }
    let privacyOpened = await waitUntil(8) { server.requests("/fedcm/privacy") > privacyBefore }
    var viaDew = false
    _ = await waitUntil(5) {
      viaDew = harness.childOpens.dropFirst(childrenBefore).contains { $0.1.state.url?.path == "/fedcm/privacy" }
      return viaDew
    }
    let madeByChromium = harness.unparented.count - unparentedBefore
    check("fedcm-open-url", id != nil && privacyOpened && viaDew && madeByChromium == 0,
          "events=\(seen()) privacy hits=\(server.requests("/fedcm/privacy")) through Dew=\(viaDew) Chromium-made=\(madeByChromium)")
    if let id = events.dialogs.last?.id { _ = await cdp("FedCm.dismissDialog", ["dialogId": id, "triggerCooldown": false]) }
    _ = await result()

    // The IdP's error: Chromium's error sheet in the bubble; "More details" opens the IdP's page in FedCM's own pop-up.
    await mode("error=1")
    let detailsBefore = server.requests("/fedcm/details")
    await ask("active", mediation: "required")
    id = await dialog("AccountChooser")
    if let id { _ = await cdp("FedCm.selectAccount", ["dialogId": id, "accountIndex": 0]) }
    let errorID = await dialog("Error")
    if let errorID { _ = await cdp("FedCm.clickDialogButton", ["dialogId": errorID, "dialogButton": "ErrorMoreDetails"]) }
    let detailsOpened = await waitUntil(8) { server.requests("/fedcm/details") > detailsBefore }
    let errored = await result()
    check("fedcm-error-dialog", errorID != nil && detailsOpened && errored.hasPrefix("\"rejected"),
          "result=\(errored) details hits=\(server.requests("/fedcm/details")) events=\(seen())")
    await mode("error=0")

    // Signed out, button mode: FedCM opens the IdP's login_url in its pop-up. Chromium makes it (the OnOpenURLFromTab
    // counter of 0055), so IdentityProvider is there and IdentityProvider.close() closes it; the accounts are fetched
    // again and the chooser follows.
    await idpPage("fedcm/logout")
    await mode("reset=1")
    let loginsBefore = server.fedcmLoginsSeen().count
    let unparentedBeforeLogin = harness.unparented.count
    await ask("active", mediation: "required")
    id = await dialog("AccountChooser", timeout: 15)
    let logins = Array(server.fedcmLoginsSeen().dropFirst(loginsBefore))
    // The one browser Chromium made is the pop-up, and it names the page that asked (the app's card goes over that page).
    let made = Array(harness.unparented.dropFirst(unparentedBeforeLogin))
    let askedBy = made.first?.unparentedOpener?.id
    if let id { _ = await cdp("FedCm.selectAccount", ["dialogId": id, "accountIndex": 0]) }
    let afterLogin = await result()
    check("fedcm-login-popup", logins == ["function"] && id != nil && afterLogin == "\"token:fixture-token\"",
          "pop-up saw IdentityProvider=\(logins) result=\(afterLogin) events=\(seen())")
    check("fedcm-login-popup-names-its-page", made.count == 1 && askedBy == t.handle.id,
          "Chromium-made=\(made.count) opener=\(askedBy.map { "\($0)" } ?? "nil") page=\(t.handle.id)")
    // Its size is FedCM's (FedCmModalDialogView: 500 pt wide, `SetContentsBounds` → `Client::OnContentsBoundsChange`), not
    // Chromium's first layout of a new pop-up window (sized from the opener's window, about 1200 pt): the card takes it.
    let asked = made.first?.state.preferredContentSize
    check("fedcm-login-popup-takes-fedcms-size", asked?.width == 500, "asked=\(asked.map { "\($0)" } ?? "nil")")

    // A mismatch (the browser thinks it's signed in, the IdP has no account): Chromium's "Continue" sheet in the bubble
    // opens the same login pop-up, then the chooser.
    await idpPage("fedcm/forget")
    await mode("reset=1")
    await ask("passive")
    let confirm = await dialog("ConfirmIdpLogin")
    if let confirm { _ = await cdp("FedCm.clickDialogButton", ["dialogId": confirm, "dialogButton": "ConfirmIdpLoginContinue"]) }
    id = await dialog("AccountChooser", timeout: 15)
    if let id { _ = await cdp("FedCm.selectAccount", ["dialogId": id, "accountIndex": 0]) }
    let mismatch = await result()
    check("fedcm-mismatch-login", confirm != nil && mismatch == "\"token:fixture-token\"", "result=\(mismatch) events=\(seen())")

    // Settings › Websites "Sign-in prompts" off: a site's own prompt is refused with no dialog; a button still works
    // (Chromium never holds active mode back by this setting).
    engine.setDefaultContentSetting(.signInPrompts, value: .block)
    await mode("reset=1")
    await ask("passive")
    let blocked = await result()
    check("fedcm-setting-blocks-passive", blocked.hasPrefix("\"rejected") && events.dialogs.isEmpty, "result=\(blocked) events=\(seen())")
    await ask("active", mediation: "required")
    id = await dialog("AccountChooser")
    check("fedcm-setting-leaves-buttons", id != nil, "events=\(seen())")
    if let id { _ = await cdp("FedCm.dismissDialog", ["dialogId": id, "triggerCooldown": false]) }
    _ = await result()
    engine.setDefaultContentSetting(.signInPrompts, value: .allow)

    withExtendedLifetime(observer) {}
    t.handle.close(force: true)
    idp.handle.close(force: true)
  }
}
