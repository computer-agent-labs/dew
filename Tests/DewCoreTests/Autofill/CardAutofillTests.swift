import Security
import XCTest
@testable import DewCore

final class SavedCardTests: XCTestCase {
  func testBrandsLuhnAndDisplay() {
    XCTAssertEqual(CardBrand.of("4242 4242 4242 4242"), .visa)
    XCTAssertEqual(CardBrand.of("5555555555554444"), .mastercard)
    XCTAssertEqual(CardBrand.of("2223003122003222"), .mastercard)
    XCTAssertEqual(CardBrand.of("378282246310005"), .amex)
    XCTAssertEqual(CardBrand.of("6011111111111117"), .discover)
    XCTAssertEqual(CardBrand.of("3566002020360505"), .jcb)
    XCTAssertTrue(CardNumber.isValid("4242-4242-4242-4242"))
    XCTAssertFalse(CardNumber.isValid("4242 4242 4242 4241"), "Luhn")
    XCTAssertFalse(CardNumber.isValid("4242"))
    XCTAssertFalse(CardNumber.isValid("4242x4242x4242x4242"))
    let card = SavedCard(number: "4242424242424242", nickname: "Work", expMonth: 4, expYear: 28)
    XCTAssertEqual(card.displayName, "Visa •••• 4242")
    XCTAssertEqual(card.expYear, 2028)
    XCTAssertEqual(card.expiry, "04/28")
    XCTAssertEqual(card.summary, "Work · Expires 04/28")
    XCTAssertEqual(SavedCard(number: "378282246310005").displayName, "Amex •••• 0005")
  }

  func testCardValues() {
    let card = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)
    let values = AutofillValues.values(for: card, secret: CardSecret(number: "4242 4242 4242 4242", nameOnCard: "Jane Appleseed"))
    XCTAssertEqual(values["cc-number"], ["4242424242424242"])
    XCTAssertEqual(values["cc-name"], ["Jane Appleseed"])
    XCTAssertEqual(values["cc-exp-month"], ["04", "4", "April", "Apr"])
    XCTAssertEqual(values["cc-exp-year"], ["2028", "28"])
    XCTAssertEqual(values["cc-exp"], ["04/28", "04/2028"])
    XCTAssertNil(values["cc-csc"], "never")
  }

  func testCardMessages() {
    let message = AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"card","card":{"number":"4242424242424242","name":"Jane","expMonth":4,"expYear":2028,"csc":"123"}}"#)
    guard case let .submitCard(_, card, secret)? = message else { return XCTFail("decodes") }
    XCTAssertEqual(card.displayName, "Visa •••• 4242")
    XCTAssertEqual(card.expiry, "04/28")
    XCTAssertEqual(secret.nameOnCard, "Jane")
    XCTAssertFalse(String(describing: message).contains("123\""), "a security code sent anyway goes nowhere")
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"card","card":{"number":"4242424242424241"}}"#), "not a card number")
    let focus = AutofillPageMessage.decode(#"{"type":"focus","token":"abcdefgh12","kind":"card","field":"cc-number","rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2}"#)
    XCTAssertNotNil(focus)
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"focus","token":"abcdefgh12","kind":"card","field":"cc-csc","rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2}"#),
                 "no list on the security code")
  }

}

final class KeychainCardStoreTests: XCTestCase {
  func testNumberOnlyInTheData() throws {
    let keychain = FakeKeychain()
    let store = KeychainAutofillStore(account: PasswordAccountScope(accountID: "acct-1", adoptsUnscopedItems: false), keychain: keychain)
    let card = SavedCard(number: "4242424242424242", nickname: "Work", expMonth: 4, expYear: 2028)
    try store.saveCard(card, secret: CardSecret(number: "4242 4242 4242 4242", nameOnCard: "Jane"))
    let item = try XCTUnwrap(keychain.items.first)
    XCTAssertEqual(item.attributes[kSecAttrType as String] as? NSNumber, NSNumber(value: KeychainAutofillStore.cardType))
    XCTAssertEqual(item.attributes[kSecAttrService as String] as? String, "dew-account:acct-1")
    let generic = String(data: try XCTUnwrap(item.attributes[kSecAttrGeneric as String] as? Data), encoding: .utf8) ?? ""
    XCTAssertTrue(generic.contains("4242"), "last four")
    XCTAssertFalse(generic.contains("424242424242"), "never the number")
    XCTAssertFalse(generic.contains("Jane"))
    XCTAssertFalse((item.attributes[kSecAttrLabel as String] as? String ?? "").contains("424242424242"))
    let data = String(data: try XCTUnwrap(item.attributes[kSecValueData as String] as? Data), encoding: .utf8) ?? ""
    XCTAssertTrue(data.contains("4242424242424242"))
    XCTAssertFalse(data.lowercased().contains("csc") || data.lowercased().contains("cvc"))

    XCTAssertEqual(try store.cards().map(\.displayName), ["Visa •••• 4242"])
    XCTAssertEqual(try store.cards().first?.id, card.id)
    XCTAssertEqual(try store.cardSecret(id: card.id), CardSecret(number: "4242424242424242", nameOnCard: "Jane"))
    XCTAssertEqual(try store.addresses(), [], "cards aren't addresses")
    XCTAssertThrowsError(try store.saveCard(card, secret: CardSecret(number: "1234"))) { XCTAssertEqual($0 as? AutofillStoreError, .invalidCard) }

    let other = KeychainAutofillStore(account: PasswordAccountScope(accountID: "acct-2", adoptsUnscopedItems: false), keychain: keychain)
    XCTAssertEqual(try other.cards(), [])
    XCTAssertNil(try other.cardSecret(id: card.id), "another account can't read it")
    try store.deleteCard(id: card.id)
    XCTAssertEqual(try store.cards(), [])
  }
}

@MainActor
final class CardAutofillControllerTests: XCTestCase {
  private let tab = UUID()
  private let token = "tok0123456789"
  private var scripts: [String] = []
  private var actions: [AutofillController.RowAction] = []
  private var pending: [AutofillController.PendingCardSave] = []
  private let visa = SavedCard(number: "4242424242424242", nickname: "Work", expMonth: 4, expYear: 2028)

  /// Refuses card saves as a Keychain error would; the rest in memory.
  private final class RefusingCardStore: AutofillStore, @unchecked Sendable {
    let base: InMemoryAutofillStore
    init(_ base: InMemoryAutofillStore) { self.base = base }
    func addresses() throws -> [SavedAddress] { try base.addresses() }
    func saveAddress(_ address: SavedAddress) throws { try base.saveAddress(address) }
    func deleteAddress(id: UUID) throws { try base.deleteAddress(id: id) }
    func cards() throws -> [SavedCard] { try base.cards() }
    func cardSecret(id: UUID) throws -> CardSecret? { try base.cardSecret(id: id) }
    func saveCard(_ card: SavedCard, secret: CardSecret) throws { throw AutofillStoreError.keychain(errSecInteractionNotAllowed) }
    func deleteCard(id: UUID) throws { try base.deleteCard(id: id) }
  }

  private func makeController(refusesCards: Bool = false) -> AutofillController {
    let memory = InMemoryAutofillStore(cards: [(visa, CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))])
    let controller = AutofillController(store: refusesCards ? RefusingCardStore(memory) : memory)
    controller.deliver = { [unowned self] _, _, script in scripts.append(script) }
    controller.acceptDelay = 0
    controller.lastPersonFocusInput = { _ in Date() }
    controller.mainFrameURL = { _ in URL(string: "https://shop.example.com/pay") }
    controller.onRowAction = { [unowned self] _, action in actions.append(action) }
    controller.onPendingCardSave = { [unowned self] _, save in pending.append(save) }
    return controller
  }

  private func send(_ controller: AutofillController, _ json: String) {
    controller.handle(name: AutofillPageScript.messageName, body: json, origin: URL(string: "https://shop.example.com"), isMainFrame: true, tabID: tab)
  }

  private func submit(_ controller: AutofillController, number: String = "4242424242424242", name: String = "Jane Appleseed", month: Int = 4, year: Int = 2028) {
    send(controller, #"{"type":"submit","token":"\#(token)","kind":"card","card":{"number":"\#(number)","name":"\#(name)","expMonth":\#(month),"expYear":\#(year)}}"#)
  }

  func testSuggestionsAndFill() throws {
    let controller = makeController()
    send(controller, #"{"type":"focus","token":"\#(token)","kind":"card","field":"cc-number","types":["cc-number","cc-exp","cc-name"],"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true}"#)
    let suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertEqual(suggestion.cards.map(\.displayName), ["Visa •••• 4242"])
    XCTAssertEqual(suggestion.addresses, [])
    XCTAssertEqual(suggestion.rowCount, 2, "cards + Manage cards…")
    XCTAssertFalse(scripts.joined().contains("4242424242424242"), "no number until a fill")
    controller.selectRow(tabID: tab, index: 0)
    let target = AutofillController.FillTarget(token: token, frameOrigin: "https://shop.example.com")
    XCTAssertEqual(actions, [.fillCard(visa, target)], "the app authenticates before the fill, the card field fixed")
    try controller.fill(tabID: tab, card: visa, target: target)
    let script = try XCTUnwrap(scripts.last)
    XCTAssertTrue(script.contains(#""kind":"card""#))
    XCTAssertTrue(script.contains(#""cc-number":["4242424242424242"]"#))
    XCTAssertTrue(script.contains(#""cc-exp":["04\/28","04\/2028"]"#))
    XCTAssertFalse(script.contains("cc-csc"))
    XCTAssertThrowsError(try controller.fill(tabID: UUID(), card: visa, target: target))
  }

  func testCardPrompts() throws {
    let controller = makeController()
    submit(controller)
    XCTAssertTrue(pending.isEmpty, "the saved card, unchanged")
    submit(controller, name: "")
    XCTAssertTrue(pending.isEmpty, "no name on the form: still the saved card")
    submit(controller, month: 9, year: 2031)
    let update = try XCTUnwrap(pending.last)
    XCTAssertTrue(update.isUpdate)
    XCTAssertEqual(update.card.id, visa.id)
    XCTAssertEqual(update.card.nickname, "Work")
    try controller.confirmCardSave(tabID: tab)
    XCTAssertEqual(controller.allCards().first?.expiry, "09/31")

    submit(controller, number: "5555555555554444", name: "Jane")
    XCTAssertEqual(pending.last?.isUpdate, false)
    XCTAssertEqual(pending.last?.card.displayName, "Mastercard •••• 4444")
    controller.dismissCardSave(tabID: tab)
    let count = pending.count
    submit(controller, number: "5555555555554444", name: "Jane")
    XCTAssertEqual(pending.count, count, "Not now: not asked again in the tab")

    // A checkout's card and address, "Save card?" closed with Esc: both go, so answering a later prompt in the tab
    // doesn't bring the card's back. One answered first: closing it changes nothing.
    func checkout(_ controller: AutofillController) {
      submit(controller, number: "378282246310005", name: "Jane")
      send(controller, #"{"type":"submit","token":"\#(token)","kind":"address","address":{"name":"Bob","street":"5 Elm St","city":"Shelbyville"}}"#)
    }
    checkout(controller)
    XCTAssertNotNil(controller.pendingCardSaves[tab])
    XCTAssertNotNil(controller.pendingSaves[tab])
    XCTAssertTrue(controller.savePromptClosed(tabID: tab, card: true))
    XCTAssertNil(controller.pendingCardSaves[tab])
    XCTAssertNil(controller.pendingSaves[tab], "Esc drops the address too")
    controller.tabDidClose(tab)
    checkout(controller)
    try controller.confirmCardSave(tabID: tab)
    XCTAssertFalse(controller.savePromptClosed(tabID: tab, card: true), "answered: the prompt closing is no Esc")
    XCTAssertNotNil(controller.pendingSaves[tab], "the address still asks")

    // "Save card" refused by the Keychain: still an answer, so the address still asks; the card asks again when sent again.
    let refusing = makeController(refusesCards: true)
    checkout(refusing)
    XCTAssertThrowsError(try refusing.confirmCardSave(tabID: tab))
    XCTAssertFalse(refusing.savePromptClosed(tabID: tab, card: true), "a refused save is no Esc")
    XCTAssertNotNil(refusing.pendingSaves[tab], "the address still asks")
    submit(refusing, number: "378282246310005", name: "Jane")
    XCTAssertNotNil(refusing.pendingCardSaves[tab], "not declined: sent again, it asks again")
  }
}

/// Card fills across frames follow Chromium's rule (`AutofillDriverRouter::IsSafeToFill`): a payment provider's frame
/// gets the card when the user started the fill there; the page's own frames get only the name and expiry; a frame of a
/// third origin gets nothing.
@MainActor
final class CardCrossFrameFillTests: XCTestCase {
  private let tab = UUID()
  private let shop = "https://shop.example.com", pay = "https://js.payments.test", ads = "https://ads.tracker.test"
  private var scripts: [String] = []
  private var origins: [String] = []
  private let visa = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)
  private var pageURL = URL(string: "https://shop.example.com/pay")!

  private func makeController() -> AutofillController {
    let store = InMemoryAutofillStore(cards: [(visa, CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))])
    let controller = AutofillController(store: store)
    controller.deliver = { [unowned self] _, origin, script in scripts.append(script); origins.append(origin) }
    controller.mainFrameURL = { [unowned self] _ in pageURL }
    controller.acceptDelay = 0
    controller.lastPersonFocusInput = { _ in Date() }
    return controller
  }

  private func send(_ c: AutofillController, _ json: String, origin: String, main: Bool) {
    c.handle(name: AutofillPageScript.messageName, body: json, origin: URL(string: origin), isMainFrame: main, tabID: tab)
  }

  private func frames(_ c: AutofillController) {
    send(c, #"{"type":"cardFrame","token":"shoptoken01","types":["cc-exp","cc-name"]}"#, origin: shop, main: true)
    send(c, #"{"type":"cardFrame","token":"paytoken001","types":["cc-exp","cc-number"]}"#, origin: pay, main: false)
    send(c, #"{"type":"cardFrame","token":"adstoken001","types":["cc-number"]}"#, origin: ads, main: false)
  }

  private func focus(_ c: AutofillController, token: String, field: String, types: [String] = [], origin: String, main: Bool) {
    let list = types.map { "\"\($0)\"" }.joined(separator: ",")
    send(c, #"{"type":"focus","token":"\#(token)","kind":"card","field":"\#(field)","types":[\#(list)],"rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2,"empty":true}"#,
         origin: origin, main: main)
  }

  /// The person picks the card in the list: the card field it fills from, fixed then.
  private func pick(_ c: AutofillController) throws -> AutofillController.FillTarget {
    try XCTUnwrap(c.cardFillTarget(tabID: tab))
  }

  /// The values sent to each frame, by token.
  private func fills() throws -> [String: [String: [String]]] {
    var out: [String: [String: [String]]] = [:]
    for script in scripts where script.contains(#""action":"fill""#) {
      let json = String(script.drop { $0 != "{" }.dropLast(2))
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
      out[object["token"] as! String] = object["values"] as? [String: [String]]
    }
    return out
  }

  func testRuleAsChromiumHasIt() {
    typealias C = AutofillController
    // (1) the triggered origin: everything.
    XCTAssertTrue(C.isSafeToFill(type: "cc-number", fieldOrigin: pay, mainOrigin: shop, triggeredOrigin: pay))
    // (2) the main origin: non-sensitive only.
    XCTAssertTrue(C.isSafeToFill(type: "cc-exp", fieldOrigin: shop, mainOrigin: shop, triggeredOrigin: pay))
    XCTAssertFalse(C.isSafeToFill(type: "cc-number", fieldOrigin: shop, mainOrigin: shop, triggeredOrigin: pay))
    // (3) triggered in the main origin: only frames where the "autofill" policy is on, the main origin's.
    XCTAssertTrue(C.isSafeToFill(type: "cc-number", fieldOrigin: shop, mainOrigin: shop, triggeredOrigin: shop))
    XCTAssertFalse(C.isSafeToFill(type: "cc-number", fieldOrigin: pay, mainOrigin: shop, triggeredOrigin: shop))
    XCTAssertFalse(C.isSafeToFill(type: "cc-exp", fieldOrigin: pay, mainOrigin: shop, triggeredOrigin: shop))
    // A third origin: nothing.
    XCTAssertFalse(C.isSafeToFill(type: "cc-name", fieldOrigin: ads, mainOrigin: shop, triggeredOrigin: pay))
  }

  func testFillStartedInThePaymentFrame() throws {
    let c = makeController()
    frames(c)
    XCTAssertEqual(c.cardFrames[tab]?.count, 3)
    focus(c, token: "paytoken001", field: "cc-number", types: ["cc-number", "cc-exp"], origin: pay, main: false)
    XCTAssertEqual(c.suggestions[tab]?.cards.count, 1, "cards are offered in the payment provider's frame")
    try c.fill(tabID: tab, card: visa, target: try pick(c))
    let sent = try fills()
    XCTAssertEqual(sent["paytoken001"]?["cc-number"], ["4242424242424242"], "the triggering frame gets the number")
    XCTAssertNil(sent["shoptoken01"]?["cc-number"], "never the number into another origin")
    XCTAssertEqual(sent["shoptoken01"]?["cc-name"], ["Jane Appleseed"], "the page's frame gets the name")
    XCTAssertEqual(sent["shoptoken01"]?["cc-exp"], ["04/28", "04/2028"])
    XCTAssertNil(sent["adstoken001"], "a third origin gets nothing")
    XCTAssertTrue(scripts.filter { $0.contains(#""action":"fill""#) }.allSatisfy { !$0.contains("cc-csc") })
    XCTAssertTrue(scripts.contains { $0.contains(#""targetOrigin":"https:\/\/js.payments.test""#) && $0.contains(#""token":"paytoken001""#) },
                  "each frame by its exact origin and token")
    // Each payload goes to its own origin's frames: the number's never to the shop's.
    for (script, origin) in zip(scripts, origins) where script.contains("4242424242424242") {
      XCTAssertEqual(origin, pay, "the number runs only in the payment provider's frames")
    }
  }

  func testFillStartedInThePageKeepsTheNumberOutOfOtherFrames() throws {
    let c = makeController()
    frames(c)
    focus(c, token: "shoptoken01", field: "cc-name", types: ["cc-name", "cc-number", "cc-exp"], origin: shop, main: true)
    try c.fill(tabID: tab, card: visa, target: try pick(c))
    let sent = try fills()
    XCTAssertEqual(sent["shoptoken01"]?["cc-number"], ["4242424242424242"], "the page's own frame: everything")
    XCTAssertNil(sent["paytoken001"], "a cross-origin frame doesn't have the autofill policy: nothing")
    XCTAssertNil(sent["adstoken001"])
  }

  func testOnlyOnSecurePages() throws {
    let c = makeController()
    pageURL = URL(string: "http://shop.example.com/pay")!
    frames(c)
    focus(c, token: "paytoken001", field: "cc-number", origin: pay, main: false)
    XCTAssertNil(c.suggestions[tab], "no cards on an http page")
    pageURL = URL(string: "https://shop.example.com/pay")!
    focus(c, token: "httptoken01", field: "cc-number", origin: "http://pay.example.com", main: false)
    XCTAssertNil(c.suggestions[tab]?.visible == true ? c.suggestions[tab] : nil, "nor in an http frame")
    focus(c, token: "paytoken001", field: "cc-number", origin: pay, main: false)
    send(c, #"{"type":"cardFrame","token":"httptoken01","types":["cc-name"]}"#, origin: "http://shop.example.com", main: false)
    try c.fill(tabID: tab, card: visa, target: try pick(c))
    XCTAssertNil(try fills()["httptoken01"], "an http frame is never filled")
    c.treatsLoopbackAsSecure = true
    XCTAssertTrue(c.isSecure(URL(string: "http://127.0.0.1:5000/")))
    XCTAssertFalse(c.isSecure(URL(string: "http://example.com/")))
    c.tabDidNavigate(tab)
    XCTAssertNil(c.cardFrames[tab], "a new document forgets the frames")
  }
}

/// A card fill starts from the card field the person picked the card in, fixed before Touch ID: a frame that posts a
/// focus while the Touch ID sheet is up gets nothing.
@MainActor
final class CardFillTargetTests: XCTestCase {
  private let tab = UUID()
  private let visa = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)

  func testAFocusDuringTouchIDDoesntMoveTheFill() throws {
    let c = AutofillController(store: InMemoryAutofillStore(cards: [(visa, CardSecret(number: "4242424242424242"))]))
    c.acceptDelay = 0
    c.lastPersonFocusInput = { _ in Date() }
    var scripts: [String] = [], actions: [AutofillController.RowAction] = []
    c.deliver = { _, _, s in scripts.append(s) }
    c.onRowAction = { _, a in actions.append(a) }
    c.mainFrameURL = { _ in URL(string: "https://shop.example.com/") }
    func focus(_ token: String, _ origin: String) {
      c.handle(name: AutofillPageScript.messageName,
               body: #"{"type":"focus","token":"\#(token)","kind":"card","field":"cc-number","types":["cc-number"],"rect":{"x":0,"y":0,"width":1,"height":1},"dpr":1,"empty":true}"#,
               origin: URL(string: origin), isMainFrame: false, tabID: tab)
    }
    focus("paytoken001", "https://js.payments.test")
    c.selectRow(tabID: tab, index: 0)          // the person picks the card; Touch ID asks
    guard case let .fillCard(card, target)? = actions.last else { return XCTFail("a card fill") }
    XCTAssertEqual(target, .init(token: "paytoken001", frameOrigin: "https://js.payments.test"))
    focus("adstoken001", "https://ads.tracker.test") // meanwhile another https frame posts a focus
    XCTAssertThrowsError(try c.fill(tabID: tab, card: card, target: target)) {
      XCTAssertEqual($0 as? AutofillController.FillError, .noField)
    }
    XCTAssertFalse(scripts.contains { $0.contains("4242424242424242") }, "the number went nowhere")
  }
}
