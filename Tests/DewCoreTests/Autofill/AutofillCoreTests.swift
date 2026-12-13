import Security
import XCTest
@testable import DewCore

final class SavedAddressTests: XCTestCase {
  private let home = SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St\nApt 4", city: "Springfield", region: "IL",
                                  postcode: "62704", country: "United States", phone: "+1 217 555 0100", email: "jane@example.com")

  func testTitleSummaryAndPostal() {
    XCTAssertEqual(home.title, "Home")
    XCTAssertEqual(home.summary, "Jane Appleseed, 12 Main St, Springfield")
    XCTAssertTrue(home.isPostalAddress)
    XCTAssertFalse(SavedAddress(fullName: "Jane", email: "jane@example.com").isPostalAddress)
    XCTAssertTrue(SavedAddress(label: "Home").isEmpty)
    XCTAssertEqual(SavedAddress(street: "  1 A St \n\n  Floor 2 ").trimmed.street, "1 A St\nFloor 2")
  }

  func testSamePlaceAndMerge() {
    var moved = home
    moved.street = "12 main st.\nApt 4"
    moved.phone = ""
    moved.email = "new@example.com"
    XCTAssertTrue(home.isSamePlace(as: moved), "street line and postcode match, case and punctuation aside")
    XCTAssertFalse(home.isSamePlace(as: SavedAddress(street: "9 Elm St", postcode: "62704")))
    let merged = home.merging(moved)
    XCTAssertEqual(merged.email, "new@example.com")
    XCTAssertEqual(merged.phone, home.phone, "empty submitted fields keep what was saved")
    XCTAssertEqual(merged.label, "Home")
    XCTAssertEqual(merged.id, home.id)
    XCTAssertTrue(home.sameContents(as: SavedAddress(label: "Other", fullName: "jane appleseed", street: "12 Main St\nApt 4", city: "Springfield",
                                                     region: "il", postcode: "62704", country: "United States", phone: "+1 217 555 0100",
                                                     email: "JANE@example.com")))

    // What filling `home` leaves in a form and its submit reports: both street lines on one line, the country's code (a
    // short text field) and the state's name (a select's text), the phone as the page formats it. Nothing new: no
    // "Save address?" (a second entry) and no "Update address?".
    let filled = SavedAddress(fullName: "Jane Appleseed", street: "12 Main St, Apt 4", city: "Springfield", region: "Illinois",
                              postcode: "62704", country: "US", phone: "+1 (217) 555-0100", email: "jane@example.com")
    XCTAssertTrue(home.sameContents(as: filled), "the same address in the form's spellings")
    XCTAssertTrue(home.isSamePlace(as: filled), "street lines joined on one line are the same street")
    var national = filled
    national.phone = "217 5550100"
    XCTAssertTrue(home.sameContents(as: national), "a phone box without the country code")
    national.email = "jane.a@example.com"
    XCTAssertEqual(home.merging(national).phone, home.phone, "an update keeps the saved +1")
    var newPhone = filled
    newPhone.phone = "+1 217 555 0199"
    XCTAssertFalse(home.sameContents(as: newPhone))
    let updated = home.merging(newPhone)
    XCTAssertEqual(updated.phone, "+1 217 555 0199", "a new detail is taken")
    XCTAssertEqual([updated.street, updated.region, updated.country], [home.street, home.region, home.country],
                   "the saved spellings stay where the form only wrote them differently")
    XCTAssertFalse(home.sameContents(as: SavedAddress(street: "12 Main St, Apt 5", city: "Springfield", region: "IL", postcode: "62704")))
  }

  func testDecodesOlderEntries() throws {
    let address = try JSONDecoder().decode(SavedAddress.self, from: Data(#"{"id":"\#(UUID().uuidString)","fullName":"Jo"}"#.utf8))
    XCTAssertEqual(address.fullName, "Jo")
    XCTAssertEqual(address.city, "")
  }
}

final class AutofillValuesTests: XCTestCase {
  func testCountriesRegionsAndPhones() {
    XCTAssertEqual(AutofillValues.countryCode(for: "United States"), "US")
    XCTAssertEqual(AutofillValues.countryCode(for: "usa"), "US")
    XCTAssertEqual(AutofillValues.countryCode(for: "gb"), "GB")
    XCTAssertEqual(AutofillValues.countryCode(for: "Deutschland") ?? "DE", "DE")
    XCTAssertNil(AutofillValues.countryCode(for: "Atlantis"))
    XCTAssertEqual(AutofillValues.regionAlternatives("CA"), ["California"])
    XCTAssertEqual(AutofillValues.regionAlternatives("new york"), ["NY"])
    XCTAssertEqual(AutofillValues.regionAlternatives("Bavaria"), [])
    XCTAssertEqual(AutofillValues.splitPhone("+44 20 7946 0958").countryCode, "+44")
    XCTAssertEqual(AutofillValues.splitPhone("+44 20 7946 0958").national, "20 7946 0958")
    XCTAssertEqual(AutofillValues.splitPhone("(217) 555-0100").countryCode, "")
  }

  func testValuesForAnAddress() {
    let values = AutofillValues.values(for: SavedAddress(fullName: "Jane Appleseed", street: "12 Main St", city: "Springfield", region: "California",
                                                         country: "United States", phone: "+1 217 555 0100"))
    XCTAssertEqual(values["name"], ["Jane Appleseed"])
    XCTAssertEqual(values["address-level1"], ["California", "CA"])
    XCTAssertEqual(values["country"], ["United States", "US"])
    XCTAssertEqual(values["tel-country-code"], ["+1"])
    XCTAssertNil(values["email"], "empty fields send nothing")
  }
}

final class AutofillPageMessageTests: XCTestCase {
  func testDecodesAndRejects() {
    let focus = AutofillPageMessage.decode(#"{"type":"focus","token":"abcdefgh12","kind":"address","field":"postal-code","types":["address-level2","cc-number","nonsense","postal-code"],"rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2,"empty":true}"#)
    XCTAssertEqual(focus, .focus(token: "abcdefgh12", kind: .address, field: "postal-code", types: ["postal-code", "address-level2"],
                                 rect: CGRect(x: 1, y: 2, width: 3, height: 4), devicePixelRatio: 2, empty: true, seq: nil),
                   "the section's types of the field's kind, the field's own first")
    XCTAssertEqual(AutofillPageMessage.decode(#"{"type":"hide","token":"abcdefgh12","seq":3}"#), .hide(token: "abcdefgh12", seq: 3))
    XCTAssertEqual(AutofillPageMessage.decode(#"{"type":"blur","token":"abcdefgh12","seq":4}"#), .blur(token: "abcdefgh12", seq: 4))
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"key","token":"abcdefgh12","key":"enter"}"#), "keys are the app's, not the page's")
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"focus","token":"abcdefgh12","kind":"address","field":"cc-number","rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2}"#),
                 "only address field types")
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"hide","token":"BAD"}"#))
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"address","address":{"name":7}}"#))
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"address","address":{"city":"\#(String(repeating: "x", count: 300))"}}"#))
    XCTAssertNil(AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"address","address":{}}"#), "nothing in it")
    let submit = AutofillPageMessage.decode(#"{"type":"submit","token":"abcdefgh12","kind":"address","address":{"name":" Jo ","street":"1 A St\n2nd floor","city":"Town"}}"#)
    guard case let .submitAddress(_, address)? = submit else { return XCTFail("submit") }
    XCTAssertEqual(address.fullName, "Jo")
    XCTAssertEqual(address.streetLines, ["1 A St", "2nd floor"])
  }
}

/// Query shapes only: tests never touch the Keychain (`FakeKeychain`).
final class KeychainAutofillStoreTests: XCTestCase {
  private func store(account: PasswordAccountScope?, keychain: FakeKeychain) -> KeychainAutofillStore {
    KeychainAutofillStore(account: account, keychain: keychain)
  }

  func testEveryQueryIsScopedToDewsAddressItems() {
    let query = KeychainAutofillStore.baseQuery(type: KeychainAutofillStore.addressType, service: "dew-account:a1", dataProtection: true, accessGroup: nil)
    XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
    XCTAssertEqual(query[kSecAttrCreator as String] as? NSNumber, NSNumber(value: KeychainPasswordStore.creator))
    XCTAssertEqual(query[kSecAttrType as String] as? NSNumber, NSNumber(value: KeychainAutofillStore.addressType))
    XCTAssertEqual(query[kSecAttrService as String] as? String, "dew-account:a1")
    let attributes = KeychainAutofillStore.itemAttributes(data: Data(), kindName: "address", label: "Home", dataProtection: true)
    XCTAssertEqual(attributes[kSecAttrLabel as String] as? String, "Dew address (Home)")
    XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    XCTAssertNil(attributes[kSecAttrSynchronizable as String], "on this Mac only")
  }

  func testSaveListUpdateDeleteAndAccounts() throws {
    let keychain = FakeKeychain()
    let scope = PasswordAccountScope(accountID: "acct-1", adoptsUnscopedItems: false)
    let mine = store(account: scope, keychain: keychain)
    var home = SavedAddress(label: "Home", fullName: "Jane", street: "1 A St", city: "Town")
    try mine.saveAddress(home)
    try mine.saveAddress(SavedAddress(fullName: "Work Jane", street: "9 B St", postcode: "123"))
    XCTAssertEqual(try mine.addresses().map(\.fullName).sorted(), ["Jane", "Work Jane"])
    XCTAssertEqual(keychain.items.count, 2)
    XCTAssertTrue(keychain.items.allSatisfy { $0.attributes[kSecAttrService as String] as? String == "dew-account:acct-1" })
    XCTAssertTrue(keychain.items.allSatisfy { ($0.attributes[kSecValueData as String] as? Data).map { !$0.isEmpty } == true },
                  "the fields are the item's data")
    XCTAssertFalse(keychain.items.contains { ($0.attributes[kSecAttrComment as String] as? String ?? "").contains("1 A St") }, "never in the attributes")

    home.city = "City"
    try mine.saveAddress(home)
    XCTAssertEqual(keychain.items.count, 2, "replaced in place")
    XCTAssertEqual(try mine.addresses().first { $0.id == home.id }?.city, "City")

    // Another account doesn't see them; neither does a signed-out session, which can't save.
    let other = store(account: PasswordAccountScope(accountID: "acct-2", adoptsUnscopedItems: false), keychain: keychain)
    XCTAssertEqual(try other.addresses(), [])
    let nobody = store(account: PasswordAccountScope(accountID: nil, adoptsUnscopedItems: false), keychain: keychain)
    XCTAssertFalse(nobody.canSave)
    XCTAssertEqual(try nobody.addresses(), [])
    XCTAssertThrowsError(try nobody.saveAddress(home)) { XCTAssertEqual($0 as? AutofillStoreError, .noAccount) }

    // A login with the same creator isn't an address.
    keychain.seed([kSecClass as String: kSecClassInternetPassword, kSecAttrCreator as String: NSNumber(value: KeychainPasswordStore.creator),
                   kSecAttrServer as String: "example.com", kSecAttrAccount as String: "jane"])
    XCTAssertEqual(try mine.addresses().count, 2)

    try mine.deleteAddress(id: home.id)
    XCTAssertEqual(try mine.addresses().map(\.fullName), ["Work Jane"])
    XCTAssertThrowsError(try mine.saveAddress(SavedAddress(label: "only a label"))) { XCTAssertEqual($0 as? AutofillStoreError, .empty) }
  }

  func testRemovingAnAccountFromThisMacDeletesItsCardsAndAddressesOnly() throws {
    for entitled in [true, false] {
      let keychain = FakeKeychain()
      keychain.entitled = entitled
      let ann = store(account: PasswordAccountScope(accountID: "ann", adoptsUnscopedItems: false), keychain: keychain)
      let bob = store(account: PasswordAccountScope(accountID: "bob", adoptsUnscopedItems: false), keychain: keychain)
      let everyone = store(account: nil, keychain: keychain)
      for (who, name) in [(ann, "Ann"), (bob, "Bob"), (everyone, "No one")] {
        try who.saveAddress(SavedAddress(fullName: name, street: "1 A St", city: "Town"))
        try who.saveCard(SavedCard(number: "4242424242424242", nickname: name, expMonth: 4, expYear: 2028),
                         secret: CardSecret(number: "4242424242424242", nameOnCard: name))
      }

      XCTAssertEqual(try ann.deleteAccountEntries(), 2, "entitled: \(entitled)")
      XCTAssertEqual(try ann.addresses(), [])
      XCTAssertEqual(try ann.cards(), [])
      XCTAssertEqual(try bob.addresses().map(\.fullName), ["Bob"], "another account's stay")
      XCTAssertEqual(try bob.cards().map(\.nickname), ["Bob"])
      let left = keychain.items.compactMap { $0.attributes[kSecAttrService as String] as? String }
      XCTAssertEqual(left.filter { $0 == KeychainAutofillStore.unscopedService }.count, 2, "no account's stay")
      XCTAssertEqual(try everyone.deleteAccountEntries(), 0, "not one account's: nothing")
      XCTAssertEqual(try store(account: PasswordAccountScope(accountID: nil, adoptsUnscopedItems: false), keychain: keychain)
                       .deleteAccountEntries(), 0, "signed out: nothing")
      XCTAssertEqual(keychain.items.count, 4)
    }
  }

  func testLoginKeychainWithoutEntitlement() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    keychain.reportedEntitlement = true
    let store = store(account: nil, keychain: keychain)
    try store.saveAddress(SavedAddress(fullName: "Jo", street: "1 A St", city: "Town"))
    XCTAssertEqual(try store.addresses().map(\.fullName), ["Jo"])
    XCTAssertTrue(keychain.items.allSatisfy(\.login))
    XCTAssertEqual(keychain.items.first?.attributes[kSecAttrService as String] as? String, KeychainAutofillStore.unscopedService)
  }
}

@MainActor
final class AutofillControllerTests: XCTestCase {
  private let tab = UUID()
  private let token = "tok0123456789"
  private var scripts: [String] = []
  private var origins: [String] = []
  private var actions: [AutofillController.RowAction] = []
  private var pending: [AutofillController.PendingSave] = []
  private var pageURL = URL(string: "https://shop.example.com/checkout")!
  private let home = SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St", city: "Springfield", postcode: "62704",
                                  email: "jane@example.com")
  private let office = SavedAddress(label: "Work", company: "Initech", street: "1 Office Park", city: "Austin")

  private func makeController(_ seed: [SavedAddress]? = nil, store: (any AutofillStore)? = nil) -> AutofillController {
    let controller = AutofillController(store: store ?? InMemoryAutofillStore(addresses: seed ?? [home, office]))
    controller.deliver = { [unowned self] _, origin, script in scripts.append(script); origins.append(origin) }
    controller.mainFrameURL = { [unowned self] _ in pageURL }
    controller.onRowAction = { [unowned self] _, action in actions.append(action) }
    controller.onPendingSave = { [unowned self] _, save in pending.append(save) }
    controller.blurDelay = .milliseconds(10)
    controller.acceptDelay = 0
    controller.lastPersonFocusInput = { _ in Date() }
    return controller
  }

  private func send(_ controller: AutofillController, _ json: String, origin: String = "https://shop.example.com", main: Bool = true) {
    controller.handle(name: AutofillPageScript.messageName, body: json, origin: URL(string: origin), isMainFrame: main, tabID: tab)
  }

  private func focus(_ controller: AutofillController, field: String = "name", types: [String] = [], origin: String = "https://shop.example.com",
                     empty: Bool = true, token: String? = nil) {
    let list = types.map { "\"\($0)\"" }.joined(separator: ",")
    send(controller, #"{"type":"focus","token":"\#(token ?? self.token)","kind":"address","field":"\#(field)","types":[\#(list)],"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":\#(empty)}"#,
         origin: origin)
  }

  private func submit(_ controller: AutofillController, _ fields: String) {
    send(controller, #"{"type":"submit","token":"\#(token)","kind":"address","address":{\#(fields)}}"#)
  }

  func testSuggestionsShowEntriesWithAValueForTheField() throws {
    let controller = makeController()
    XCTAssertFalse(controller.handle(name: "dew.passwords", body: "{}", origin: nil, isMainFrame: true, tabID: tab))
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.addresses, [home], "the office entry has no name")
    focus(controller, field: "address-line1")
    let suggestion = try XCTUnwrap(controller.suggestions[tab])
    XCTAssertEqual(suggestion.addresses, [home, office])
    XCTAssertEqual(suggestion.rowCount, 3, "entries + Manage addresses")
    XCTAssertTrue(scripts.last!.contains(#""showing":true"#))
    XCTAssertEqual(AutofillController.value(of: home, for: "family-name"), "Appleseed")
    XCTAssertEqual(AutofillController.value(of: home, for: "given-name"), "Jane")

    XCTAssertEqual(suggestion.selectedIndex, -1, "nothing highlighted: ⏎ alone takes no row")
    XCTAssertFalse(controller.handleKey(tabID: tab, key: .enter), "the page's own Enter")
    XCTAssertTrue(actions.isEmpty)
    XCTAssertTrue(controller.handleKey(tabID: tab, key: .down))
    XCTAssertTrue(controller.handleKey(tabID: tab, key: .down))
    XCTAssertTrue(controller.handleKey(tabID: tab, key: .enter))
    XCTAssertEqual(actions, [.fill(office)])
    XCTAssertEqual(controller.suggestions[tab]?.visible, false)
    focus(controller, field: "address-line1")
    controller.selectRow(tabID: tab, index: 2)
    XCTAssertEqual(actions.last, .manage(.address))
  }

  func testNoListWhenInactiveOtherSiteFilledOrPasswordsShow() {
    let controller = makeController()
    controller.isActive = false
    focus(controller)
    XCTAssertNil(controller.suggestions[tab])
    // "Fill cards and addresses with Dew" off: a new address submitted isn't asked to be saved either.
    submit(controller, #""name":"Bob","street":"5 Elm St","city":"Shelbyville""#)
    XCTAssertNil(controller.pendingSaves[tab], "no save offer while off")
    // Turned off while a save waits for its answer: it goes, unanswered (on again, the same address asks again).
    controller.isActive = true
    submit(controller, #""name":"Carol","street":"7 Oak St","city":"Ogdenville""#)
    XCTAssertNotNil(controller.pendingSaves[tab])
    controller.isActive = false
    XCTAssertNil(controller.pendingSaves[tab], "the waiting save goes when turned off")
    XCTAssertTrue(controller.pendingCardSaves.isEmpty)
    controller.isActive = true
    submit(controller, #""name":"Carol","street":"7 Oak St","city":"Ogdenville""#)
    XCTAssertNotNil(controller.pendingSaves[tab], "not declined: it asks again")
    controller.dismissSave(tabID: tab)
    focus(controller, origin: "https://ads.other.com")
    XCTAssertNil(controller.suggestions[tab], "a frame of another site")
    focus(controller, empty: false)
    XCTAssertNil(controller.suggestions[tab])
    controller.otherListVisible = { _ in true }
    focus(controller)
    XCTAssertNil(controller.suggestions[tab]?.visible == true ? controller.suggestions[tab] : nil, "the logins' list goes first")
    controller.otherListVisible = { _ in false }
    focus(controller, origin: "https://pay.example.com")
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "same site, another host")
    XCTAssertEqual(makeController([]).suggestions[tab], nil)
  }

  func testFillTargetsTheReportingFrame() throws {
    let controller = makeController()
    XCTAssertThrowsError(try controller.fill(tabID: tab, address: home)) { XCTAssertEqual($0 as? AutofillController.FillError, .noField) }
    focus(controller, field: "postal-code", types: ["postal-code", "address-level2", "given-name"])
    try controller.fill(tabID: tab, address: home)
    let script = try XCTUnwrap(scripts.last)
    XCTAssertEqual(origins.last, "https://shop.example.com", "sent to the reporting frame's origin alone")
    XCTAssertTrue(script.contains(#""action":"fill""#))
    XCTAssertTrue(script.contains(#""token":"\#(token)""#))
    XCTAssertTrue(script.contains(#""pageOrigin":"https:\/\/shop.example.com""#))
    XCTAssertTrue(script.contains(#""postal-code":["62704"]"#))
    XCTAssertTrue(script.contains(#""name":["Jane Appleseed"]"#), "a given-name field takes its part of the name")
    XCTAssertFalse(script.contains("jane@example.com") || script.contains("12 Main St"), "no values for fields the form doesn't have")
    pageURL = URL(string: "https://evil.test/")!
    XCTAssertThrowsError(try controller.fill(tabID: tab, address: home)) { XCTAssertEqual($0 as? AutofillController.FillError, .notSameSite) }
  }

  func testSavePrompts() throws {
    let controller = makeController()
    // Already saved (as filled, fewer fields): nothing to ask.
    submit(controller, #""name":"Jane Appleseed","street":"12 Main St","city":"Springfield","postcode":"62704""#)
    XCTAssertTrue(pending.isEmpty)
    // Not a postal address: nothing to ask.
    submit(controller, #""name":"Jane","email":"j@example.com""#)
    XCTAssertTrue(pending.isEmpty)
    // The same place with a new phone: update.
    submit(controller, #""name":"Jane Appleseed","street":"12 Main St","city":"Springfield","postcode":"62704","phone":"555""#)
    let update = try XCTUnwrap(pending.last)
    XCTAssertTrue(update.isUpdate)
    XCTAssertEqual(update.address.id, home.id)
    XCTAssertEqual(update.address.phone, "555")
    XCTAssertEqual(update.address.email, home.email)
    try controller.confirmSave(tabID: tab)
    XCTAssertEqual(controller.allAddresses().first { $0.id == home.id }?.phone, "555")
    XCTAssertNil(controller.pendingSaves[tab])

    // A new one, declined: not asked again in the tab, asked in another.
    submit(controller, #""name":"Bob","street":"5 Elm St","city":"Shelbyville""#)
    XCTAssertEqual(pending.last?.isUpdate, false)
    controller.dismissSave(tabID: tab)
    let count = pending.count
    submit(controller, #""name":"Bob","street":"5 Elm St","city":"Shelbyville","country":"""#)
    XCTAssertEqual(pending.count, count)
    controller.tabDidClose(tab)
    submit(controller, #""name":"Bob","street":"5 Elm St","city":"Shelbyville""#)
    XCTAssertEqual(pending.count, count + 1)
  }

  /// A page can post any message through `window.dew.postMessage`. A made-up focus and a made-up key fill nothing:
  /// keys come only from the app (the person's own presses), and a row isn't taken in the list's first half second.
  func testPageMessagesCantPickARow() throws {
    let controller = makeController()
    controller.acceptDelay = 0.5
    var clock = Date(timeIntervalSince1970: 1000)
    controller.now = { clock }
    controller.onRowAction = { [unowned controller] tab, action in if case .fill(let a) = action { try? controller.fill(tabID: tab, address: a) } }
    pageURL = URL(string: "http://evil.example/")!
    controller.lastPersonFocusInput = { _ in nil }
    let forgedFocus = #"{"type":"focus","token":"forged0000","kind":"address","field":"postal-code","types":["postal-code"],"rect":{"x":0,"y":0,"width":1,"height":1},"dpr":1,"empty":true}"#
    send(controller, forgedFocus, origin: "http://evil.example")
    XCTAssertNil(controller.suggestions[tab], "no list without the person's click or Tab")
    // The person clicks the page: a focus right after opens the list.
    let personInput: Date? = clock
    controller.lastPersonFocusInput = { _ in personInput }
    for body in [#"{"type":"focus","token":"forged0000","kind":"address","field":"postal-code","types":["postal-code"],"rect":{"x":0,"y":0,"width":1,"height":1},"dpr":1,"empty":true}"#,
                 #"{"type":"key","token":"forged0000","key":"down"}"#, #"{"type":"key","token":"forged0000","key":"enter"}"#] {
      send(controller, body, origin: "http://evil.example")
    }
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "the list shows (a focus right after the person's click)")
    XCTAssertFalse(scripts.contains { $0.contains(#""action":"fill""#) }, "but nothing picked a row")
    // The person's keys: a row isn't taken in its first half second, then is.
    controller.handleKey(tabID: tab, key: .down)
    controller.handleKey(tabID: tab, key: .enter)
    XCTAssertFalse(scripts.contains { $0.contains(#""action":"fill""#) }, "too early")
    clock += 0.6
    controller.handleKey(tabID: tab, key: .enter)
    let fill = try XCTUnwrap(scripts.last { $0.contains(#""action":"fill""#) })
    XCTAssertTrue(fill.contains("62704"))
    XCTAssertFalse(fill.contains("jane@example.com"), "only the types the form reported")
  }

  /// The list opens for the field the person clicked or tabbed to; it may show again for that field (typing, a scroll),
  /// until the person clicks or tabs elsewhere; a page can't open it later for another field, or that one.
  func testTheListOpensOnlyAfterThePersonsClickOrTab() {
    let controller = makeController()
    var clock = Date(timeIntervalSince1970: 1000), personInput: Date? = nil
    controller.now = { clock }
    controller.lastPersonFocusInput = { _ in personInput }
    focus(controller, field: "name")
    XCTAssertNil(controller.suggestions[tab], "no click yet")
    personInput = clock
    clock += 0.2
    var underCard = true
    controller.opensLists = { _ in !underCard }
    focus(controller, field: "name")
    XCTAssertNotEqual(controller.suggestions[tab]?.visible, true, "not under one of the page's cards")
    underCard = false
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "right after the click")
    controller.hide(tabID: tab)
    clock += 30
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "the same field again (after typing, a scroll)")
    controller.hide(tabID: tab)
    focus(controller, field: "email", token: "othertoken01")
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "another field, no new click")
    personInput = clock + 1   // the person clicks elsewhere
    clock += 5
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "the person moved on: not that field either")
    personInput = clock
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.visible, true, "clicked again")
    controller.handleKey(tabID: tab, key: .escape)
    clock += 2
    focus(controller, field: "name")
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "dismissed with ⎋: not again without a click")
  }

  func testNoPromptWhileTheStoreCantSave() {
    final class Locked: AutofillStore, @unchecked Sendable {
      func addresses() throws -> [SavedAddress] { [] }
      func saveAddress(_ address: SavedAddress) throws { throw AutofillStoreError.noAccount }
      func deleteAddress(id: UUID) throws {}
      func cards() throws -> [SavedCard] { [] }
      func cardSecret(id: UUID) throws -> CardSecret? { nil }
      func saveCard(_ card: SavedCard, secret: CardSecret) throws { throw AutofillStoreError.noAccount }
      func deleteCard(id: UUID) throws {}
      var canSave: Bool { false }
    }
    let controller = makeController(store: Locked())
    submit(controller, #""name":"Bob","street":"5 Elm St","city":"Shelbyville""#)
    XCTAssertTrue(pending.isEmpty)
  }

  func testDeliverToFrameAndStaleHidePreservesBlurTimer() async throws {
    let controller = makeController()
    controller.blurDelay = .milliseconds(40)
    var payloads: [AutofillPageScript.DispatchPayload] = []
    controller.deliverToFrame = { _, payload in payloads.append(payload) }

    send(controller, #"{"type":"focus","token":"\#(token)","kind":"address","field":"name","types":["name","email"],"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"seq":2}"#)
    XCTAssertTrue(scripts.isEmpty, "deliverToFrame takes precedence over URL-matched JS deliver")
    XCTAssertEqual(payloads.last?.action, .list)
    XCTAssertEqual(payloads.last?.token, token)
    XCTAssertEqual(payloads.last?.showing, true)

    // Stale hide (wrong token or older seq) must not cancel a pending blur-hide timer.
    let blurHidden = expectation(description: "blur timer hides suggestion")
    controller.deliverToFrame = { _, payload in
      payloads.append(payload)
      if payload.action == .list && payload.showing == false { blurHidden.fulfill() }
    }
    send(controller, #"{"type":"blur","token":"\#(token)","seq":3}"#)
    controller.hide(tabID: tab, token: "wrongtoken01", seq: 99)
    controller.hide(tabID: tab, token: token, seq: 1)
    await fulfillment(of: [blurHidden], timeout: 1)
    controller.deliverToFrame = { _, payload in payloads.append(payload) }
    XCTAssertEqual(controller.suggestions[tab]?.visible, false, "stale hide must not cancel pending blur hide")

    // Exact-frame fill delivers via deliverToFrame with matching token, pageOrigin, expectedFieldId, and companion=false.
    send(controller, #"{"type":"focus","token":"\#(token)","kind":"address","field":"name","fieldId":7,"types":["name","email"],"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"seq":4}"#)
    try controller.fill(tabID: tab, address: home)
    XCTAssertTrue(scripts.isEmpty)
    XCTAssertEqual(payloads.last?.action, .fill)
    XCTAssertEqual(payloads.last?.token, token)
    XCTAssertEqual(payloads.last?.pageOrigin, "https://shop.example.com")
    XCTAssertEqual(payloads.last?.expectedFieldId, 7)
    XCTAssertEqual(payloads.last?.companion, false)
    XCTAssertEqual(payloads.last?.values?["name"], ["Jane Appleseed"])

    // Card Touch-ID target binds fieldId: moving focus to a second payment form in the same frame invalidates the fill.
    let visa = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)
    let cardController = makeController(store: InMemoryAutofillStore(cards: [(visa, CardSecret(number: "4242424242424242", nameOnCard: "Jane"))]))
    send(cardController, #"{"type":"focus","token":"\#(token)","kind":"card","field":"cc-number","fieldId":1,"types":["cc-number"],"rect":{"x":10,"y":20,"width":200,"height":30},"dpr":2,"empty":true,"seq":1}"#)
    let cardTarget = try XCTUnwrap(cardController.cardFillTarget(tabID: tab))
    XCTAssertEqual(cardTarget.fieldId, 1)
    send(cardController, #"{"type":"focus","token":"\#(token)","kind":"card","field":"cc-number","fieldId":2,"types":["cc-number"],"rect":{"x":10,"y":80,"width":200,"height":30},"dpr":2,"empty":true,"seq":2}"#)
    XCTAssertThrowsError(try cardController.fill(tabID: tab, card: visa, target: cardTarget)) { err in
      XCTAssertEqual(err as? AutofillController.FillError, .noField)
    }
  }
}
