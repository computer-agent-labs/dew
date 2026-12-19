# Dew's own passkey store

2026-11-26: Dew makes and keeps passkeys itself, the way password manager extensions such as Bitwarden do, and
answers sites' WebAuthn as this Mac's passkey authenticator. No Apple entitlement is needed: that's only for Apple's
own passkeys (system passkeys).

## How it works

**Where Dew answers: in the engine.** Chromium patch `0067-dew-passkey-authenticator` (in release engines from
`4C4C4469` on) adds Dew's authenticator where Chromium builds the Mac's platform authenticators
(`FidoDiscoveryFactory::MaybeCreatePlatformDiscovery`), in place of Chrome's profile (Touch ID) authenticator, which
Dew never had (it needs Chrome's keychain group). Dew's authenticator reports the same type (`kTouchID`), so the dialog
controller's "this Mac" paths all apply: the account list, the create step, passkey autofill. Its three calls go to the
app in-process, as JSON (bytes base64url), through `dew_passkeys_set_handler` / `dew_passkeys_answer`. Every
call also carries the asking page: `browserId` (its CefBrowser id, 0 when unknown) and `mainFrame` (the request came
from the page's main frame, not an iframe), which `ChromeAuthenticatorRequestDelegate::ConfigureDiscoveries` hands
the next discovery just before Chromium makes it, in the same task:

| Call | Chromium sends | Dew answers |
|---|---|---|
| `list` | `rpId`, `allow` (credential ids) | `passkeys` [{`id`, `userId`, `name`, `displayName`}]: no keys |
| `make` | `rpId`, `clientDataHash`, `user` {`id`, `name`, `displayName`}, `algorithms`, `exclude`, `uv` | `authenticatorData`, `attestationObject`, `credentialId`; or `noAlgorithm`, `excluded`, `denied`, `noAccount`, `error` |
| `get` | `rpId`, `clientDataHash`, `allow`, `uv` | `assertions` [{`authenticatorData`, `signature`, `credentialId`, `user`}]; or `notRecognized`, `denied`, `error` |

A call Chromium cancels (the page aborts, times out or leaves) takes the Touch ID prompt down; a yes that arrives
anyway saves and signs nothing (`denied`), so a canceled create never replaces the account's passkey. A create's
transports are `internal` only (Dew answers no phone over hybrid).

Chromium keeps doing what makes a passkey phishing-proof and what pages must not touch: the origin and rpId checks
(related origins and cross-origin iframes included), clientDataJSON and its hash, timeouts and aborts, real
`PublicKeyCredential` objects, `credProps`, the JSON methods. The renderer never sees a key. The patch also answers
`isUserVerifyingPlatformAuthenticatorAvailable` with the app's (the Mac can verify the person), hands a conditional
request's passkeys to the app instead of Chrome's autofill dropdown (`dew_passkeys_set_conditional_handler`; a pick
comes back with `dew_passkeys_conditional_select`, "a phone or security key" with
`dew_passkeys_conditional_other`), lets passkey autofill through the native gate (patch 0049) when the app sets
`DEW_ENGINE_PASSKEY_STORE` (a conditional create stays refused: Dew makes no passkey without its card), and adds to
patch 0029's card state: the step `chromeProfileCreatePasskey` (Dew's save card,
answered by action 11), a passkey row's `source` ("dew", "icloud", "phone", "other") and `userId` (its account), and
a create's `user`. Marker:
`dew_passkeys_v1`.

Rejected: answering at the renderer gate (Dew would redo the origin checks and clientDataJSON itself and hand pages
fake credential objects, which some sites detect) and `webAuthenticationProxy` (an allowlisted extension API that turns
conditional mediation off).

**The app.** `DewPasskeys.mm` registers the handlers before `CefInitialize` (when the app asks for it,
`EngineOptions.passkeyStore`, which the engine harness doesn't; the engine has 0067 and 0029; and
`DEW_ENGINE_NO_PASSKEY_STORE` isn't set) and sets `DEW_ENGINE_PASSKEY_STORE`; `CEFBrowserEngine` gives each call to the
`PasskeyStoreHost`, `PasskeyService` (DewCore), which asks the person and answers with what `PasskeyAuthenticator`
makes. `PasswordsSystem+Passkeys.swift` makes the service over the store and installs it.

**With patch 0029 and system passkeys.** Same controller: Dew is one more way in the card's list, beside a phone and a security
key, and with system passkeys beside "Passwords" (iCloud Keychain is a discovery of its own, `kICloudKeychain`, which the
controller already shows beside the Mac's). Without 0067's exports nothing changes: no passkeys, and the gate keeps
passkey autofill in the page.

## The WebAuthn work (Level 3, §6; CTAP 2.2 for the calls)

`PasskeyAuthenticator` (DewCore, pure Swift, CryptoKit):

- **Keys:** ES256 only (COSE −7, P-256, RFC 9053). A request without −7 in `pubKeyCredParams` is refused before the
  person is asked (`noAlgorithm`). Credential id: 16 random bytes. Signatures DER (§6.5.5).
- **authenticatorData (§6.1):** rpIdHash ‖ flags ‖ signCount ‖ attested credential data on create (§6.5.1: Dew's
  AAGUID `8acc0de4-1c3a-4248-80e4-fe003e99cffc`, the id, the COSE EC2 key). No extensions.
- **Flags:** UP always; UV after Touch ID; BE always (the key can sync, and BE never changes, §6.1.3); BS while the
  item syncs.
- **Sign count:** always 0 (§6.1.1: a synced key can't keep a counter).
- **Attestation:** `none` (§8.7), whatever the site asks.
- **Discoverable only (§6.2.2).** A create for the same rpId and user handle replaces the old passkey (§6.3.2 step 7).
- **`excludeCredentials`:** one of Dew's for the site → `excluded`, after the person's yes (§6.3.2: consent before
  saying it exists); the page gets `InvalidStateError`, the card says "Already saved in Dew".
- **`allowCredentials`:** Dew's for the site that it names; empty: all of them.
- **Touch ID** (`LocalPasskeyVerifier`, LAContext `.deviceOwnerAuthentication`: Touch ID, an Apple Watch or the Mac's
  password) before every create and sign-in: "Dew wants to save a passkey for github.com" / "…sign in to github.com",
  "…sign in to github.com as octocat" when one passkey answers (the site's account name as plain words on one line,
  `PasskeyService.sheetName`). Where Touch ID can answer in Dew's view, Dew's passkey card asks instead (below, UI):
  this sheet is then only its Use Password and what happens when Touch ID gives up, and the way on a Mac where Touch ID
  can't answer there. A Mac that can't verify the person goes on with UV 0 where the site allows it and refuses
  where it requires UV. Only E2E runs answer without asking (`AllowingPasskeyVerifier`); a copy with another bundle id
  keeps the in-memory store but asks as a release build does.

**What pages see then:** `isUserVerifyingPlatformAuthenticatorAvailable()` true; `isConditionalMediationAvailable()`
true; `getClientCapabilities()` `passkeyPlatformAuthenticator`, `userVerifyingPlatformAuthenticator`,
`conditionalGet`, `hybridTransport` true; `conditionalCreate` and `immediateGet` false (immediate sign-ins stay
refused).

## Storage and sync

`KeychainPasskeyStore`: one generic password per passkey, beside the logins (`KeychainPasswordStore`'s configuration):
Dew's creator 'DewB', type 'DwPK'; service the Dew account's security domain (`dew-account:<id>`, or `dew-passkeys`
undivided); account `<rpId>/<credential id, base64url>`; label "github.com (octocat)". What lists need (`Passkey`: ids,
names, created) is JSON in the item's generic attribute, so listing never reads a key; the item's data is the P-256
private key (32 bytes), read only after Touch ID. No last-used date in the item, so a sign-in never rewrites a synced
item.

The same keychain configuration as the logins: the data-protection keychain in Dew's shared access group
(`<team>.com.dewbrowser.shared`), always synchronizable, as the logins (BS set); a build without the entitlement (an ad
hoc dev build) uses the login keychain, as its logins do, where nothing syncs. A replacing create adds the new passkey
before deleting the old one, so a failed write never loses a key. Each Dew account's own; signed out with
logins kept per account, nothing is listed or saved.

Not Secure Enclave: a key made there can never leave that Mac, so it couldn't sync or reach iOS. A software key in the
Keychain (encrypted at rest; end-to-end encrypted in iCloud Keychain) is the model Apple's own passkeys and Bitwarden
use. No per-item biometric access control either: that makes items this-device-only.

## UI (Dew's own)

- **Save (create):** the passkey card's `chromeProfileCreatePasskey`: "Save a passkey for github.com?" / "octocat ·
  Saved in Dew. You sign in with Touch ID." (+ "It stays in Dew after you close this workspace." in a private one).
  Save, Other Ways, Cancel. Then Touch ID, then "Passkey saved". Where Touch ID can answer in Dew's view, the card's
  first step has a Touch ID strip instead of Save ("octocat · Saved in Dew."; the strip: the system's glyph, "Save with
  Touch ID", Use Password, which goes under the words ("Or use password") when they don't both fit; then Cancel and
  Other Ways): the touch is the Save, kept for that request alone until the store takes it; the sign-in card for one
  of Dew's passkeys does the same for Continue ("As octocat.", "Sign in with Touch ID"), and a pick among several asks
  in the card (the pre-approval: `PasskeyPreApprovals`, one use, that page, site, kind and account, 5 s). A create the
  site doesn't steer to a phone or a security key (its attachment or hints) starts here when the Mac isn't set up for
  iCloud Keychain passkeys (Apple's device check on macOS 26.2 and later; before 26.2, signed in to iCloud, as in
  Chrome), never on a phone's QR code: there 0067 turns off Chromium's iCloud Keychain default for creates
  (`set_should_create_in_icloud_keychain(false)`), which Chromium still picks for google.com or when its
  `webauthn.create_in_icloud_keychain` pref says so, and with no iCloud Keychain way listed (an app without the
  browser passkey entitlement) the controller would fall through to the QR code. On a Mac set up for them, Chromium's
  choice stands, as in Chrome: the create opens macOS's passkey sheet first, and its Cancel brings back the list of
  ways, Dew among them. That's 0067's update in `engine-cef-patches/pending/`; a release engine without it turns the
  default off on every Mac, so its creates start here. Other Ways lists Dew first, then a phone and a security key,
  and the Mac's Passwords too in a build that claims Apple's browser passkey capability.
- **Sign in (modal):** Dew's passkeys are the card's rows, first (subtitle "Dew"), under "Sign in to github.com / Choose a
  passkey, or another way."; one passkey: "As octocat? Dew asks for Touch ID." with Continue.
- **Sign in with no card of Chromium's:** a request that names a passkey on this Mac (the site sends `allowCredentials`,
  usually after a username) skips Chromium's steps (Chromium leaves the confirmation to the authenticator's Touch ID),
  and so does a pick in Dew's list under the field. Where Touch ID can answer in Dew's view, the store's question then
  shows as Dew's card of its own over the asking page (`StorePasskeyQuestion`, found by 0067's `browserId`: the page,
  or the Peek or pop-up it shows over): the one-passkey sign-in card ("Sign in to github.com", "As octocat.", or "With
  one of your passkeys in Dew." when several could answer), its Touch ID strip the Continue, Cancel the only other way.
  A touch signs in ("Signed in"); Use Password asks with the sheet; Cancel, Esc and leaving the page are no, as the
  sheet's Cancel was; the page giving up takes the card down. With no Touch ID in Dew's view, or a page Dew doesn't
  show, the sheet asks as before. A Dew Agent job's page that no window shows is turned down instead, as Chromium's
  cards are there, and Dew Agent asks the person to sign in on that page.
- **Excluded / Touch ID canceled:** "Already saved in Dew" / "Not signed in · Touch ID was canceled." (the steps
  Chromium shares with security keys, told apart by the store's last answer to that page,
  `PasskeyService.recentStatus`).
- **Autofill:** Dew's list under the sign-in field (`FieldSuggestions`): the
  page's passkeys first ("octocat · Passkey for github.com"), then "Use a phone or security key", then the logins. A
  pick: Touch ID in Dew's card (above), and the page signs in. On a Mac where Touch ID can answer in Dew's view, the
  highlighted passkey of Dew's shows the Touch ID glyph in ⏎'s place (`ListTouchID`), and a touch signs in with it, no
  card: the touch is kept for that one sign-in (`PasskeyPreApprovals`), as a card's first step is, and the store takes
  it as the person verified. The list's controller picks only the row the wait was armed for, while it is still the
  highlighted one (`ListTouchPicking`). A login, one-time code or card picked there with ⏎ or a click asks for Touch ID
  in Dew's card over the page the same way (`FillAsk`), not macOS's prompt. Only Dew's and Apple Passwords' passkeys
  are listed. Known limit: a password
  manager extension that answers passkeys itself (1Password, Bitwarden) replaces the page's `navigator.credentials`,
  so it takes the site's request, autofill and button alike, before Chromium (and Dew's store) sees it.
- **Settings › Passwords:** a "Passkeys" section under the logins (same search; read once per change and at each
  unlock, so passkeys another Mac synced in show at the next unlock), a passkey's card: the site in its header, Username,
  Name, Created, Kept ("Synced with iCloud Keychain" / "On this Mac"), Delete Passkey → Delete permanently. No key is
  shown, nothing is edited.

`dew dialog` lists the card and can only cancel it (0029's rule). No `dew` command reads passkeys.

## WebKit pages

WebKit has no hook for another authenticator (the WebAuthn panel it exposes drives only WebKit's own), so on a WebKit
page Dew answers the way password manager extensions do in every browser: a script in the page's world, at document
start in the main frame (`WebKitPasskeys.shim`), takes `navigator.credentials.create/get` calls with `publicKey`, and
`isUserVerifyingPlatformAuthenticatorAvailable`, `isConditionalMediationAvailable` and `getClientCapabilities`, and
keeps WebKit's own functions to hand back to. The page's world has no message handler of Dew's (no `window.webkit`, as
in Safari): the script hands a private `MessagePort` to a relay in Dew's own content world (`WebKitPasskeys.relay`, main
frame) at document start, before any of the page's scripts run, and the relay posts its requests to the `dewPasskeys`
handler there (a reply handler, `WebKitPasskeyPage`) and sends each answer back over the port to the request it answers.
The relay takes the first port only, so the page can't reach the channel, and it forwards only the script's own
messages. Dew's scripts go ahead of a page's other user scripts, also when they change on an open page
(`WebKitFieldScripts.pageScripts`), so an extension's page-world wrapper of `navigator.credentials` sees a request before
Dew's script, as on a Chromium page. The handler does what Chromium does for 0067's store:

- The origin is the frame's as WebKit gives it (`WKFrameInfo.securityOrigin`), never what the page says: https, or http
  on localhost. The rpId is the page's host, or a parent of it that isn't a public suffix (`PublicSuffixList`);
  anything else is the page's `SecurityError`.
- Before any card, Chromium's other checks (`WebKitPasskeys.admit`): the main frame of a page shown past a certificate
  error (Continue anyway) gets no WebAuthn at all, Dew's or WebKit's, with Chromium's `NotAllowedError` (its frames
  keep WebKit's own, as below); one request at a time, so a
  second is refused ("A request is already pending."), except that a modal request ends a waiting conditional one.
- clientDataJSON is written as browsers write it (`type`, `challenge`, `origin`, `crossOrigin` false) and its SHA-256 is
  the store's `clientDataHash`; the same `list`, `make` and `get` calls go to `PasskeyService`, with the page's
  `browserId`.
- Dew's card shows the steps Chromium's dialog would (`WebKitPasskeyRequest`): the save card, the sign-in card for one
  of Dew's passkeys, or Dew's passkeys and the other ways. Touch ID in the card, the pre-approvals and the store's own
  card work as on Chromium pages. A sign-in with none of Dew's passkeys for the site, a create the site steers to a phone
  or a security key, a conditional create, an immediate sign-in, and "Phone, tablet or security key" or "Passwords" in
  the card go to WebKit's own function: macOS's passkey sheet in a build with the browser passkey capability, a refusal
  in one without. WebKit refuses a request whose document isn't focused, and the card had the keyboard, so the page
  takes it back once the card goes, and the request goes on when the document says it's focused (a second at most).
- A conditional sign-in puts Dew's passkeys in Dew's list under the sign-in field (`PasskeyAutofillDelegate`); a pick
  signs in, "Use a phone or security key" hands the request to WebKit without conditional mediation.
- The page gets `PublicKeyCredential` and response objects (their prototypes, with `toJSON`,
  `getClientExtensionResults` with `credProps`, `getTransports`, `getAuthenticatorData`, `getPublicKey` and
  `getPublicKeyAlgorithm`). The page's signal and timeout end the request and take the card down; so does its
  document going. Cancel on the card cancels the store's call (macOS's sheet for it goes, nothing is saved).

Weaker than on a Chromium page: frames keep WebKit's own WebAuthn (Dew can't read their permissions policy), related
origins (`.well-known/webauthn`) aren't followed, and a page can tell the functions aren't native.

## Tests

- Unit (`PasskeyAuthenticatorTests`): CBOR against RFC 8949's examples; create read back independently (CBOR decoded,
  the COSE key rebuilt in CryptoKit, a sign-in's signature verified with it); flags per sync and verification; ES256
  only, exclude, replace on the same user handle, other accounts kept; allow lists and exact rpIds; the engine calls
  (Touch ID before every create and sign-in, never for a list, no key in a list, consent before "excluded", refusals
  before asking, a request canceled during Touch ID saves nothing, the card's status per page); the Keychain items (class, service per account, access group, sync, no secret outside the data),
  per-account lists, sync off and on again (re-saved in place), the login keychain without the entitlement.
  `PasswordsControllerTests.testPasskeyRowsComeFirst`: the list's rows and their actions.
- E2E (`ui/prompts: Dew's own passkey store*`, real engine with 0067): the fixture relying party
  (`Tests/Fixtures/dialogs/passkey-rp.html`, on localhost) creates a passkey through Dew's save card and checks with
  WebCrypto the "none" attestation, rpIdHash, flags, sign count, COSE key, AAGUID (Dew's or zeros: the site leaves
  attestation out; the log says which), transports and clientDataJSON; signs in from the
  card and from Dew's list under its field, verifying each signature with the key it got; a create with the passkey
  excluded gets `InvalidStateError`; Settings lists it; no Chromium window throughout.
- Unit (`WebKitPasskeysTests`): rpIds and origins, clientDataJSON, what stays WebKit's, what a request is answered
  before any card (a table: a secure page, past a certificate error, an insecure page, another site's rpId, a reused
  id, a second modal request, a modal one ending a conditional one, a second conditional one), the store's refusals as
  the page's errors, the card's steps (Cancel while the store runs cancels its call), `getPublicKey()` read from the
  COSE map by label (with a lookalike of the coordinates in an earlier entry), and a WKWebView page that saves a
  passkey in Dew and signs in with it, its signature checked with the key the page got, with the passkey script and
  its relay installed in either order. `WebKitFieldScriptsTests.testThePageCanNeitherSeeNorBendDewsScripts`: with
  the passkey script in the page, the page has no `window.webkit`, a port it sends isn't taken, and requests still
  reach Dew. E2E (`webkit-passkeys`): both store specs again on a WebKit page, before and after captures, and a page
  shown past a certificate error (the self-signed fixture, after Continue anyway) refused for a create and a sign-in
  with no card of Dew's.
- Self-tests: the engine harness doesn't turn the store on (`EngineOptions.passkeyStore`, the app's alone), so the
  `prompts` self-tests keep Chromium's own answers.
- By hand: webauthn.io, then github.com and google.com (add a passkey, sign out, sign in with it, from the
  field and from the button).

## Later

FIDO Credential Exchange (CXF/CXP) export and import; the iOS app reading the synced items and its credential provider
extension; a macOS credential provider extension (Dew's passkeys in Safari and other apps); Dew as a hybrid (caBLE)
authenticator for other devices; conditional create (a password upgraded to a passkey); the Signal API; PRF and
largeBlob; listing Dew's AAGUID in the community registry (an outside step).
