import CoreGraphics
import DewCore
import XCTest

/// `dew point`'s rules: the text Dew draws for an agent, how long each stays, and where its parts go over the page.
final class AgentPointingTests: XCTestCase {
  typealias Book = AgentPointingBook<String, Int>
  let page = UUID(), other = UUID()
  let now = Date(timeIntervalSince1970: 1_000)

  // MARK: Text

  func testTextIsOneLinePlainAndCapped() {
    XCTAssertEqual(try AgentPointing.text("  Solve\nthis\t one ", limit: 40, what: "label").get(), "Solve this one")
    // Direction overrides and zero-width characters could make it read as something else: they go.
    XCTAssertEqual(try AgentPointing.text("Pay \u{202E}here\u{202C}\u{200B}", limit: 40, what: "label").get(), "Pay here")
    XCTAssertEqual(try AgentPointing.text(String(repeating: "a", count: 40), limit: 40, what: "label").get().count, 40)
    XCTAssertEqual(AgentPointing.text(String(repeating: "a", count: 41), limit: 40, what: "label"),
                   .failure(AgentPointing.TextProblem(description: "the label is 41 characters: 40 at most")))
    XCTAssertEqual(AgentPointing.text(" \n ", limit: 40, what: "note"), .failure(AgentPointing.TextProblem(description: "the note is empty")))
  }

  func testNoWebAddresses() {
    for text in ["Go to https://example.com", "see www.example.com", "HTTP://X", "evil.com/login", "Sign in at paypal-secure.co",
                 "evil . com", "evil[.]com", "evil[dot]com", "evil (dot) com", "evil。com", "(go to EVIL.COM.)", "pаypal.com", "192.168.1.1:8080",
                 "localhost:3000", "bank.xn--p1ai"] {
      XCTAssertEqual(AgentPointing.text(text, limit: 140, what: "note"),
                     .failure(AgentPointing.TextProblem(description: "the note can't have a web address in it")), text)
    }
    // Words with dots that aren't places: kept.
    for text in ["Use v1.2 of the form", "e.g. your work email", "It costs $3.50", "Type the code, then press Done.", "U.S. only",
                 "Sign in here...", "dot your i's", "Sign in. Click Continue", "Done. Next, the code",
                 "Click the green dot to start", "Tap the dot at the top", "The red dot in the corner", "Press the dot now",
                 "Dot dot dot"] {
      XCTAssertNoThrow(try AgentPointing.text(text, limit: 140, what: "note").get(), text)
    }
  }

  func testInvisibleCharactersGoButEmojiStayWhole() {
    // A Hangul filler, a soft hyphen, a word joiner and a tag character: gone.
    XCTAssertEqual(try AgentPointing.text("Pay\u{3164}\u{00AD}here\u{2060}\u{E0041}", limit: 40, what: "label").get(), "Payhere")
    XCTAssertEqual(try AgentPointing.text("\u{3164}\u{3164}", limit: 40, what: "label").map { $0 }, .failure(
      AgentPointing.TextProblem(description: "the label is empty")))
    // A joined emoji and one with its selector: whole.
    XCTAssertEqual(try AgentPointing.text("Ask 👩‍💻 ❤️", limit: 40, what: "label").get(), "Ask 👩‍💻 ❤️")
    // A joiner that joins no emoji: gone.
    XCTAssertEqual(try AgentPointing.text("a\u{200D}b", limit: 40, what: "label").get(), "ab")
    // Wide spaces are spaces.
    XCTAssertEqual(try AgentPointing.text("Solve\u{3000}this", limit: 40, what: "label").get(), "Solve this")
  }

  func testLifeAndIDs() {
    XCTAssertEqual(try AgentPointing.life(nil).get(), AgentPointing.defaultLife)
    XCTAssertEqual(try AgentPointing.life("30").get(), 30)
    XCTAssertEqual(try AgentPointing.life("600").get(), 600)
    for bad in ["0", "601", "-5", "soon", "nan", "inf"] { XCTAssertThrowsError(try AgentPointing.life(bad).get(), bad) }
    XCTAssertTrue(AgentPointing.isUsableID("captcha-1"))
    XCTAssertFalse(AgentPointing.isUsableID(""))
    XCTAssertFalse(AgentPointing.isUsableID("a b"))
    XCTAssertFalse(AgentPointing.isUsableID("é"))
    XCTAssertFalse(AgentPointing.isUsableID(String(repeating: "x", count: 25)))
  }

  // MARK: Lifetimes

  func testIDsAreNumberedAndReplaced() throws {
    var book = Book()
    XCTAssertEqual(try book.add(1, id: nil, on: page, key: "a", life: 60, now: now).get().id, "1")
    XCTAssertEqual(try book.add(2, id: nil, on: page, key: "a", life: 60, now: now).get().id, "2")
    XCTAssertEqual(try book.add(3, id: "captcha", on: page, key: "a", life: 60, now: now).get().id, "captcha")
    // The same id again replaces it.
    let again = try book.add(4, id: "captcha", on: page, key: "a", life: 60, now: now).get()
    XCTAssertEqual(again.replaced?.item, 3)
    XCTAssertEqual(book.entries(on: page).map(\.item), [1, 2, 4])
    // A gap is filled first.
    book.clear("1", on: page, keys: ["a"])
    XCTAssertEqual(try book.add(5, id: nil, on: page, key: "a", life: 60, now: now).get().id, "1")
    // Each page numbers its own.
    XCTAssertEqual(try book.add(6, id: nil, on: other, key: "a", life: 60, now: now).get().id, "1")
  }

  func testAnotherAgentsIDAndTheCap() {
    var book = Book()
    _ = book.add(1, id: "x", on: page, key: "a", life: 60, now: now)
    XCTAssertEqual(book.add(2, id: "x", on: page, key: "b", life: 60, now: now).map { $0.id }, .failure(.notYours))
    for n in 2...AgentPointing.perPage { _ = book.add(n, id: nil, on: page, key: "a", life: 60, now: now) }
    XCTAssertEqual(book.entries(on: page).count, AgentPointing.perPage)
    XCTAssertEqual(book.add(99, id: nil, on: page, key: "a", life: 60, now: now).map { $0.id }, .failure(.full))
    // Replacing one is still allowed when full.
    XCTAssertEqual(book.add(100, id: "x", on: page, key: "a", life: 60, now: now).map { $0.id }, .success("x"))
  }

  func testWhatEndsThem() {
    var book = Book()
    _ = book.add(1, id: "a1", on: page, key: "a", life: 30, now: now)
    _ = book.add(2, id: "a2", on: page, key: "a", life: 90, now: now)
    _ = book.add(3, id: "b1", on: page, key: "b", life: 30, now: now)
    _ = book.add(4, id: "q", on: other, key: "a", life: nil, question: UUID(), now: now)
    XCTAssertEqual(book.nextExpiry, now.addingTimeInterval(30))
    // Time: the question's has none.
    XCTAssertEqual(book.expire(now: now.addingTimeInterval(30)), 2)
    XCTAssertEqual(book.entries(on: page).map { $0.id }, ["a2"])
    XCTAssertEqual(book.nextExpiry, now.addingTimeInterval(90))
    XCTAssertEqual(book.entries(on: other).map { $0.id }, ["q"])
    // Clearing is the agent's own only.
    _ = book.add(5, id: "b2", on: page, key: "b", life: 30, now: now)
    XCTAssertEqual(book.clear(nil, on: page, keys: ["a"]), 1)
    XCTAssertEqual(book.entries(on: page).map { $0.id }, ["b2"])
    // Stop or the session ending: on every page.
    XCTAssertEqual(book.ended(["b"]), 1)
    XCTAssertTrue(book.entries(on: page).isEmpty)
    XCTAssertNil(book.pages[page], "a page with none left is gone")
  }

  func testQuestionsAndPages() {
    var book = Book()
    let question = UUID()
    _ = book.add(1, id: "ask", on: page, key: "a", life: nil, question: question, now: now)
    _ = book.add(2, id: "x", on: page, key: "a", life: 60, now: now)
    XCTAssertNil(book.entries(on: page).first?.until)
    XCTAssertEqual(book.answered(question), 1)
    XCTAssertEqual(book.entries(on: page).map { $0.id }, ["x"])
    // A new document takes the rest.
    XCTAssertEqual(book.pageChanged(page), 1)
    XCTAssertTrue(book.entries(on: page).isEmpty)
  }

  func testUpdateMovesOnlyWhatsThere() {
    var book = Book()
    _ = book.add(1, id: "x", on: page, key: "a", life: 60, now: now)
    XCTAssertTrue(book.update("x", on: page) { $0 = 7 })
    XCTAssertFalse(book.update("y", on: page) { $0 = 8 })
    XCTAssertEqual(book.entries(on: page).map(\.item), [7])
  }

  // MARK: Layout

  let view = CGSize(width: 1000, height: 700)

  func testTagSitsBesideTheBoxElseAboveElseBelowAndInView() {
    let size = CGSize(width: 160, height: 23)
    let box = CGRect(x: 100, y: 200, width: 300, height: 40)
    XCTAssertEqual(AgentPointingLayout.tag(size: size, box: box, view: view), CGRect(x: 408, y: 208.5, width: 160, height: 23),
                   "beside it on the right, level with it")
    // No room on the right: above its top right.
    let right = CGRect(x: 700, y: 200, width: 280, height: 40)
    XCTAssertEqual(AgentPointingLayout.tag(size: size, box: right, view: view), CGRect(x: 820, y: 173, width: 160, height: 23))
    // No room on the right or above: below.
    let corner = CGRect(x: 700, y: 5, width: 280, height: 40)
    XCTAssertEqual(AgentPointingLayout.tag(size: size, box: corner, view: view).minY, 49)
    // Off the marker.
    let marker = CGRect(x: 800, y: 160, width: 200, height: 30)
    XCTAssertEqual(AgentPointingLayout.tag(size: size, box: right, view: view, avoid: [marker]).minY, 244)
    // Something beside a small box at the left edge, and nowhere else free: pulled in.
    let left = CGRect(x: 2, y: 200, width: 40, height: 40)
    let next = CGRect(x: 40, y: 150, width: 200, height: 130)
    XCTAssertEqual(AgentPointingLayout.tag(size: size, box: left, view: view, avoid: [next]).minX, AgentPointingLayout.margin)
  }

  func testNoteGoesBesideTheBox() {
    let size = CGSize(width: 240, height: 80)
    let box = CGRect(x: 100, y: 300, width: 200, height: 40)
    let note = AgentPointingLayout.note(size: size, box: box, view: view)
    XCTAssertEqual(note.minX, box.maxX + AgentPointingLayout.noteGap, "right of it")
    XCTAssertEqual(note.midY, box.midY)
    // No room on the right: left.
    let right = CGRect(x: 700, y: 300, width: 200, height: 40)
    XCTAssertEqual(AgentPointingLayout.note(size: size, box: right, view: view).maxX, right.minX - AgentPointingLayout.noteGap)
    // Wide: below.
    let wide = CGRect(x: 50, y: 100, width: 900, height: 40)
    XCTAssertEqual(AgentPointingLayout.note(size: size, box: wide, view: view).minY, wide.maxY + AgentPointingLayout.noteGap)
    // For an arrow: off its lower right corner, further off.
    let far = AgentPointingLayout.note(size: size, box: box, view: view, far: true)
    XCTAssertEqual(far.minY, box.maxY + AgentPointingLayout.arrowGap * 0.6)
    XCTAssertGreaterThan(far.maxX, box.maxX)
    // At the bottom right: off its upper left corner.
    let corner = CGRect(x: 700, y: 600, width: 200, height: 40)
    let up = AgentPointingLayout.note(size: size, box: corner, view: view, far: true)
    XCTAssertLessThan(up.maxY, corner.minY)
    XCTAssertLessThan(up.minX, corner.minX)
  }

  func testNoteWithNowhereWholeHidesLeastOfTheBox() {
    let size = CGSize(width: 240, height: 80)
    let box = CGRect(x: 20, y: 20, width: 960, height: 660)
    let note = AgentPointingLayout.note(size: size, box: box, view: view)
    XCTAssertTrue(CGRect(origin: .zero, size: view).insetBy(dx: AgentPointingLayout.margin, dy: AgentPointingLayout.margin).contains(note))
  }

  func testArrowRunsFromNoteEdgeToBoxEdge() throws {
    let note = CGRect(x: 400, y: 300, width: 200, height: 60)
    let box = CGRect(x: 100, y: 310, width: 200, height: 40)
    let arrow = try XCTUnwrap(AgentPointingLayout.arrow(from: note, to: box))
    XCTAssertEqual(arrow.start.x, note.minX, accuracy: 0.5, "leaves the note's left edge")
    XCTAssertEqual(arrow.end.x, box.maxX + 4, accuracy: 0.5, "ends just off the box's right edge")
    XCTAssertEqual(cos(arrow.angle), -1, accuracy: 0.001, "arriving square to it, leftward")
    XCTAssertEqual(arrow.neck.y, arrow.end.y, accuracy: 0.01, "straight under the head")
    XCTAssertEqual(arrow.neck.x - arrow.end.x, AgentPointingLayout.arrowNeck, accuracy: 0.01)
    XCTAssertEqual(arrow.control1.y, arrow.start.y, accuracy: 0.01, "leaving square to the note's edge")
    XCTAssertFalse(arrow.fades)
    XCTAssertNil(AgentPointingLayout.arrow(from: note, to: note.insetBy(dx: 10, dy: 10)), "none when they touch")
  }

  /// A note's arrow: a note below-right of a wide field with another field just under it (a form's Member ID over
  /// Date of birth) lands on the field's right side, inside its height, not on the edge it shares with the field below.
  func testANotesArrowLandsOnItsOwnBoxsSide() throws {
    let member = CGRect(x: 540, y: 354, width: 260, height: 34)
    let below = CGRect(x: 540, y: 398, width: 260, height: 34)
    let note = CGRect(x: 770, y: 450, width: 236, height: 76)
    let arrow = try XCTUnwrap(AgentPointingLayout.arrow(from: note, to: member, facingSide: true))
    XCTAssertEqual(arrow.end.x, member.maxX + 4, accuracy: 0.5, "on the side facing the note")
    XCTAssertTrue(arrow.end.y > member.minY + 6 && arrow.end.y < member.maxY - 6, "well inside its own height: \(arrow.end)")
    XCTAssertFalse(below.insetBy(dx: -4, dy: -4).contains(arrow.end), "nowhere near the field below")
    XCTAssertEqual(cos(arrow.angle), -1, accuracy: 0.001, "arriving square to that side, leftward")
    let plain = try XCTUnwrap(AgentPointingLayout.arrow(from: note, to: member))
    XCTAssertEqual(plain.end.y, member.maxY + 4, accuracy: 0.5, "without it, as a question's arrow: the edge toward the middle")
  }

  // The dentist form, whose notes must never point in the wrong order: Insurance, Member ID, Date of birth, one under
  // the other, 34 pt tall, 10 pt apart.
  let insurer = CGRect(x: 540, y: 310, width: 260, height: 34)
  let member = CGRect(x: 540, y: 354, width: 260, height: 34)
  let dob = CGRect(x: 540, y: 398, width: 260, height: 34)
  let form = CGSize(width: 1280, height: 800)

  func formSpots() -> [AgentPointingLayout.Spot] {
    [.init(id: "member", size: CGSize(width: 320, height: 64), box: member, gap: AgentPointingLayout.arrowGap),
     .init(id: "dob", size: CGSize(width: 180, height: 30), box: dob, gap: AgentPointingLayout.noteGap),
     .init(id: "insurer", size: CGSize(width: 130, height: 24), box: insurer, gap: AgentPointingLayout.tagGap, tag: true)]
  }

  /// Notes and tags read top to bottom in the order of their fields, whatever order they came in, and none covers another.
  func testStackedNotesKeepTheirFieldsOrderWhateverTheCallOrder() throws {
    let spots = formSpots()
    for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2], [0, 2, 1], [2, 0, 1], [1, 2, 0]] {
      let frames = AgentPointingLayout.stack(order.map { spots[$0] }, view: form)
      let i = try XCTUnwrap(frames["insurer"]), m = try XCTUnwrap(frames["member"]), d = try XCTUnwrap(frames["dob"])
      XCTAssertLessThan(i.minY, m.minY, "\(order)")
      XCTAssertLessThan(m.minY, d.minY, "\(order)")
      XCTAssertEqual(AgentPointingLayout.stack(spots, view: form), frames, "the same wherever it starts")
      for (a, b) in [(i, m), (m, d), (i, d)] { XCTAssertFalse(a.intersects(b), "\(a) \(b)") }
      for frame in [i, m, d] { XCTAssertFalse([insurer, member, dob].contains { $0.intersects(frame) }, "off the fields") }
    }
    let frames = AgentPointingLayout.stack(spots, view: form)
    XCTAssertEqual(frames["insurer"]?.minX, insurer.maxX + AgentPointingLayout.tagGap,
                   "the tag beside its field, as in the reference layout")
    XCTAssertEqual(frames["insurer"]?.midY, insurer.midY, "level with it")
  }

  /// Long notes that would cover each other go down in order, each just clear of the one before; the one that moved off
  /// its field takes a leader, and its leader crosses no other note.
  func testLongNotesPushDownInOrder() throws {
    let tall = CGSize(width: 240, height: 90)
    let spots = [AgentPointingLayout.Spot(id: "a", size: tall, box: insurer, gap: AgentPointingLayout.noteGap),
                 .init(id: "b", size: tall, box: member, gap: AgentPointingLayout.noteGap),
                 .init(id: "c", size: tall, box: dob, gap: AgentPointingLayout.noteGap)]
    let frames = AgentPointingLayout.stack(spots.reversed(), view: form)
    let a = try XCTUnwrap(frames["a"]), b = try XCTUnwrap(frames["b"]), c = try XCTUnwrap(frames["c"])
    XCTAssertEqual(a.midY, insurer.midY, "the first stays level with its field")
    XCTAssertEqual(a.minX, insurer.maxX + AgentPointingLayout.noteGap,
                   "its leader doesn't pass it: the reference layout's gap")
    XCTAssertEqual(b.minX, member.maxX + AgentPointingLayout.leaderRoom, "its leader passes it: room for the leader")
    XCTAssertEqual(c.minX, dob.maxX + AgentPointingLayout.leaderRoom)
    XCTAssertEqual(b.minY, a.maxY + AgentPointingLayout.stackGap, "the next just clear of it")
    XCTAssertEqual(c.minY, b.maxY + AgentPointingLayout.stackGap)
    XCTAssertFalse(AgentPointingLayout.isAway(a, from: spots[0]))
    XCTAssertTrue(AgentPointingLayout.isAway(c, from: spots[2]), "far below its field: a leader")
    let leader = try XCTUnwrap(AgentPointingLayout.arrow(from: c, to: dob, facingSide: true))
    XCTAssertEqual(leader.start.x, c.minX, accuracy: 0.5, "it leaves the note's side facing the field")
    for t in stride(from: 0.0, through: 1.0, by: 0.05) {
      let u = 1 - t
      let curve = CGPoint(x: u * u * u * leader.start.x + 3 * u * u * t * leader.control1.x + 3 * u * t * t * leader.control2.x + t * t * t * leader.neck.x,
                          y: u * u * u * leader.start.y + 3 * u * u * t * leader.control1.y + 3 * u * t * t * leader.control2.y + t * t * t * leader.neck.y)
      let neck = CGPoint(x: leader.neck.x + (leader.end.x - leader.neck.x) * t, y: leader.neck.y + (leader.end.y - leader.neck.y) * t)
      for p in [curve, neck] { XCTAssertFalse(a.contains(p) || b.contains(p), "the leader crosses no other note: \(p)") }
    }
  }

  /// Only the note moved off its box and those its leader passes move out for it; one above and one below stay beside
  /// their boxes at the usual gap.
  func testOnePushedNoteLeavesTheOthersBesideTheirBoxes() throws {
    let tall = CGSize(width: 240, height: 120), short = CGSize(width: 180, height: 30)
    let top = CGRect(x: 540, y: 200, width: 260, height: 34), low = CGRect(x: 540, y: 620, width: 260, height: 34)
    let spots = [AgentPointingLayout.Spot(id: "top", size: short, box: top, gap: AgentPointingLayout.noteGap),
                 .init(id: "b", size: tall, box: member, gap: AgentPointingLayout.noteGap),
                 .init(id: "c", size: tall, box: dob, gap: AgentPointingLayout.noteGap),
                 .init(id: "low", size: short, box: low, gap: AgentPointingLayout.noteGap),
                 .init(id: "tag", size: CGSize(width: 120, height: 24), box: insurer, gap: AgentPointingLayout.tagGap, tag: true)]
    let frames = AgentPointingLayout.stack(spots, view: form)
    let c = try XCTUnwrap(frames["c"])
    XCTAssertTrue(AgentPointingLayout.isAway(c, from: spots[2]), "pushed off its field")
    XCTAssertEqual(c.minX, dob.maxX + AgentPointingLayout.leaderRoom)
    XCTAssertEqual(frames["b"]?.minX, member.maxX + AgentPointingLayout.leaderRoom, "its leader passes this one")
    XCTAssertEqual(frames["top"]?.minX, top.maxX + AgentPointingLayout.noteGap, "above: as it was")
    XCTAssertEqual(frames["low"]?.minX, low.maxX + AgentPointingLayout.noteGap, "below: as it was")
    XCTAssertEqual(frames["tag"]?.minX, insurer.maxX + AgentPointingLayout.tagGap, "a tag above it: as it was")
  }

  /// A run that would end below the view moves up together, in order, and stays in it.
  func testAStackNearTheBottomShiftsUp() throws {
    let low = CGSize(width: 1280, height: 520)
    let tall = CGSize(width: 240, height: 90)
    let spots = [AgentPointingLayout.Spot(id: "a", size: tall, box: insurer, gap: AgentPointingLayout.noteGap),
                 .init(id: "b", size: tall, box: member, gap: AgentPointingLayout.noteGap),
                 .init(id: "c", size: tall, box: dob, gap: AgentPointingLayout.noteGap)]
    let frames = AgentPointingLayout.stack(spots, view: low)
    let a = try XCTUnwrap(frames["a"]), b = try XCTUnwrap(frames["b"]), c = try XCTUnwrap(frames["c"])
    XCTAssertEqual(c.maxY, low.height - AgentPointingLayout.margin, "the last at the bottom")
    XCTAssertEqual(b.maxY, c.minY - AgentPointingLayout.stackGap, "the one above it moved up too")
    XCTAssertEqual(a.maxY, b.minY - AgentPointingLayout.stackGap)
    XCTAssertLessThan(a.minY, b.minY)
  }

  /// No room on the right (a narrow page): the other side, then below, the order kept.
  func testANarrowPageFallsBackAndKeepsTheOrder() throws {
    let narrow = CGSize(width: 420, height: 800)
    let a = CGRect(x: 60, y: 100, width: 300, height: 34), b = CGRect(x: 60, y: 144, width: 300, height: 34)
    let spots = [AgentPointingLayout.Spot(id: "b", size: CGSize(width: 240, height: 46), box: b, gap: AgentPointingLayout.noteGap),
                 .init(id: "a", size: CGSize(width: 240, height: 46), box: a, gap: AgentPointingLayout.noteGap)]
    let frames = AgentPointingLayout.stack(spots, view: narrow)
    let fa = try XCTUnwrap(frames["a"]), fb = try XCTUnwrap(frames["b"])
    XCTAssertLessThan(fa.minY, fb.minY)
    XCTAssertFalse(fa.intersects(fb))
    for frame in [fa, fb] {
      XCTAssertTrue(CGRect(origin: .zero, size: narrow).insetBy(dx: AgentPointingLayout.margin, dy: 0).contains(frame), "in view: \(frame)")
      XCTAssertFalse(frame.intersects(a) || frame.intersects(b), "off both fields: \(frame)")
    }
  }

  /// A note can't pass for Dew's site line (`--site`: "example.com · …"): a note starting with a site is a note with a
  /// web address, refused as any is; look-alikes and other dots too.
  func testANoteCantImitateDewsSiteLine() {
    for note in ["apple.com · Sign in here", "\u{0430}pple.com · Sign in here", "xn--pple-43d.com · Sign in here", "accounts.google.com · Your password",
                 "apple\u{3002}com · Sign in here"] {
      guard case .failure(let problem) = AgentPointing.text(note, limit: AgentPointing.noteLimit, what: "note") else { return XCTFail(note) }
      XCTAssertEqual(problem.description, "the note can't have a web address in it", note)
    }
    if case .failure = AgentPointing.text("Your member ID · on your card", limit: AgentPointing.noteLimit, what: "note") { XCTFail("no site, fine") }
  }

  func testLongArrowShowsOnlyItsEndAimedAtWhereItLeaves() throws {
    let banner = CGRect(x: 600, y: 20, width: 380, height: 60)
    let box = CGRect(x: 100, y: 560, width: 120, height: 40)
    let arrow = try XCTUnwrap(AgentPointingLayout.arrow(from: banner, to: box))
    XCTAssertTrue(arrow.fades)
    XCTAssertEqual(hypot(arrow.start.x - arrow.end.x, arrow.start.y - arrow.end.y), AgentPointingLayout.arrowStub, accuracy: 0.5)
    // Its tail aims at the banner: it leaves its start toward the first control, straight away from the banner's middle.
    let away = CGVector(dx: arrow.control1.x - arrow.start.x, dy: arrow.control1.y - arrow.start.y)
    let toBanner = CGVector(dx: banner.midX - arrow.start.x, dy: banner.midY - arrow.start.y)
    XCTAssertEqual((away.dx * toBanner.dy - away.dy * toBanner.dx) / hypot(away.dx, away.dy) / hypot(toBanner.dx, toBanner.dy), 0,
                   accuracy: 0.001)
    XCTAssertLessThan(away.dx * toBanner.dx + away.dy * toBanner.dy, 0)
    XCTAssertEqual(sin(arrow.angle), 1, accuracy: 0.001, "landing square on the box's top, downward (y grows down)")
  }

  func testOffViewSign() {
    XCTAssertNil(AgentPointingLayout.offView(CGRect(x: 10, y: 690, width: 50, height: 50), view: view), "partly in view")
    let below = try? XCTUnwrap(AgentPointingLayout.offView(CGRect(x: 300, y: 1200, width: 50, height: 50), view: view))
    XCTAssertEqual(below?.edge, .bottom)
    XCTAssertEqual(below?.along, 325)
    XCTAssertEqual(AgentPointingLayout.offView(CGRect(x: 300, y: -200, width: 50, height: 50), view: view)?.edge, .top)
    XCTAssertEqual(AgentPointingLayout.offView(CGRect(x: -400, y: 300, width: 50, height: 50), view: view)?.edge, .left)
    XCTAssertEqual(AgentPointingLayout.offView(CGRect(x: 1400, y: 300, width: 50, height: 50), view: view)?.edge, .right)
    // Along the edge, kept off the corners.
    XCTAssertEqual(AgentPointingLayout.offView(CGRect(x: -900, y: 1200, width: 50, height: 50), view: view)?.along,
                   AgentPointingLayout.margin + 40)
  }

  func testEdgeSignsSpreadApart() {
    // Two off the top at the same place: side by side, in order, gap between.
    let both = AgentPointingLayout.spread([("1", .top, 500, 100), ("2", .top, 500, 120)], view: view)
    XCTAssertEqual(both["1"], 500)
    XCTAssertEqual(both["2"], 500 + 50 + 6 + 60)
    // Apart already: left where they are.
    let apart = AgentPointingLayout.spread([("1", .top, 200, 100), ("2", .bottom, 200, 100), ("3", .top, 700, 100)], view: view)
    XCTAssertEqual(apart, ["1": 200, "2": 200, "3": 700])
    // Crowded at the far end: pushed back in, still apart.
    let end = AgentPointingLayout.spread([("1", .right, 680, 22), ("2", .right, 680, 22)], view: view)
    XCTAssertEqual(end["2"], 700 - AgentPointingLayout.margin - 11)
    XCTAssertEqual(end["1"], 700 - AgentPointingLayout.margin - 22 - 6 - 11)
  }

  func testWhatComesToNothingIsUndone() throws {
    var book = Book()
    // Two at once get different ids: the first is in the list while the page is asked.
    let first = try book.add(0, id: nil, on: page, key: "a", life: 60, now: now).get()
    let second = try book.add(0, id: nil, on: page, key: "b", life: 60, now: now).get()
    XCTAssertEqual([first.id, second.id], ["1", "2"])
    // The first isn't on the page: it goes, the second stays.
    book.undo(first, on: page)
    XCTAssertEqual(book.entries(on: page).map { $0.id }, ["2"])
    // The second is found: it gets its item, by its serial.
    XCTAssertTrue(book.update(second.id, on: page, serial: second.serial) { $0 = 5 })
    XCTAssertEqual(book.entries(on: page).map(\.item), [5])
    // Replacing one and coming to nothing puts the old one back.
    let replacing = try book.add(9, id: "2", on: page, key: "b", life: 60, now: now).get()
    book.undo(replacing, on: page)
    XCTAssertEqual(book.entries(on: page).map(\.item), [5])
    // One taken down meanwhile (a new document, Stop) isn't changed or brought back.
    let gone = try book.add(7, id: "x", on: page, key: "a", life: 60, now: now).get()
    book.pageChanged(page)
    XCTAssertFalse(book.update(gone.id, on: page, serial: gone.serial) { $0 = 8 })
    book.undo(gone, on: page)
    XCTAssertTrue(book.entries(on: page).isEmpty)
    // A later one under the same id isn't the earlier call's to change.
    let earlier = try book.add(1, id: "y", on: page, key: "a", life: 60, now: now).get()
    _ = book.add(2, id: "y", on: page, key: "a", life: 60, now: now)
    XCTAssertFalse(book.update("y", on: page, serial: earlier.serial) { $0 = 3 })
    XCTAssertEqual(book.entries(on: page).map(\.item), [2])
  }
}
