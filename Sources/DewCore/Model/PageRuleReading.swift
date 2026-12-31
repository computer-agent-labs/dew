import Foundation

/// What Dew asks a page for a rule: whether it has what the trigger names.
public struct PageQuestion: Equatable, Sendable {
  public var trigger: RuleTrigger
  /// Where the site says the same thing now, asked when the page doesn't have it yet (`FreshLook`).
  public var fresh: FreshLook?

  public init(_ trigger: RuleTrigger, fresh: FreshLook? = nil) { self.trigger = trigger; self.fresh = fresh }

  var plan: [String: Any] {
    var out: [String: Any] = ["has": Self.plan(trigger.has)]
    if let had = trigger.had { out["had"] = Self.plan(had) }
    if let fresh { out["fresh"] = ["path": fresh.path, "within": fresh.within] }
    return out
  }
  private static func plan(_ condition: PageCondition) -> [String: Any] {
    var out: [String: Any] = ["text": condition.text.map { $0.lowercased() }]
    if let part = condition.part { out["part"] = part.plan }
    return out
  }
}

/// A small read-only address of a site that says now what one of its pages may still show as it was. Dew's own list, never
/// a tweak's: a tweak can't have Dew ask a site for an address. GitHub's pull requests only: its own link previews.
public struct FreshLook: Equatable, Sendable {
  public var path: String
  /// The parts of the answer that take the place of the trigger's part of the page.
  public var within: String

  /// For a trigger about the pull request's own label, on a pull request's page.
  public static func at(_ url: URL?, for trigger: RuleTrigger) -> FreshLook? {
    let shape = RuleTrigger(has: trigger.has, pages: GitHubPullRequests.pages)
    guard trigger.has.part == GitHubPullRequests.label, !trigger.has.text.isEmpty, let url, url.scheme?.lowercased() == "https",
          let thing = shape.thing(url), thing.hasPrefix("github.com/") else { return nil }
    return FreshLook(path: "\(thing.dropFirst("github.com".count))/hovercard", within: ".State[title]")
  }
}

/// The parts of a page that say some words and nothing else, for a rule drafted with the words alone. Found by what stays
/// when the words change: an id, a test attribute or a plain class without the words in it.
public struct PagePlaces: Equatable, Sendable {
  public struct Place: Equatable, Sendable {
    public var text: String, selector: String
  }
  public static let most = 5
  public var all: [Place]

  /// `script`'s answer. A selector is the page's own naming, so only plain ones are taken.
  public init(_ value: Any?) {
    all = (value as? [[String: Any]] ?? []).compactMap { one in
      guard let text = one["text"] as? String, let selector = one["selector"] as? String,
            selector.range(of: #"^[A-Za-z0-9_\-#.\[\]=" ]{2,160}$"#, options: .regularExpression) != nil,
            PageCondition(part: PageTweakTarget(selector: selector), text: [text]).isPlaced else { return nil }
      return Place(text: text, selector: selector)
    }
    all = Array(all.prefix(Self.most))
  }

  /// What Dew Agent is told when a rule has only words.
  public var advice: String {
    let start = "A word can be anywhere on a page, so a rule needs the one part that says it. "
    guard !all.isEmpty else {
      return start + "No part of this page says just that now: take the part that shows how it stands now from snapshot, by role and name, and give the words as its text."
    }
    return start + "This page says it in: " + all.map { "{\"selector\": \"\($0.selector.replacingOccurrences(of: "\"", with: "\\\""))\", \"text\": \"\($0.text)\"}" }.joined(separator: ", ")
      + ". Use the one they mean, for “had” and “has” alike."
  }

  public static func script(_ words: [String]) -> String {
    let json = (try? JSONSerialization.data(withJSONObject: words)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    return "(\(finding))(\(json))"
  }

  private static let finding = #"""
  given => {
    const flat = s => String(s == null ? '' : s).replace(/\s+/g, ' ').trim().toLowerCase();
    const words = new Map(given.map(word => [flat(word), word]));
    const drawn = el => el.getClientRects().length > 0 && getComputedStyle(el).visibility === 'visible';
    const steady = v => !!v && /^[A-Za-z][A-Za-z0-9_-]{1,59}$/.test(v) && !/\d{3}/.test(v)
      && ![...words.keys()].some(word => word.split(' ').some(w => w.length > 2 && v.toLowerCase().includes(w)));
    const own = el => {
      if (steady(el.id)) return '#' + el.id;
      for (const name of ['data-testid', 'data-test-id', 'data-test', 'data-qa', 'data-component', 'itemprop']) {
        if (steady(el.getAttribute(name))) return '[' + name + '="' + el.getAttribute(name) + '"]';
      }
      const plain = [...el.classList].filter(c => steady(c) && /^[a-z]+([-_]+[a-z]+)*$/.test(c)).slice(0, 2);
      return plain.length ? '.' + plain.join('.') : '';
    };
    const out = [], seen = new Set();
    if (!document.body) return out;
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(), tries = 0; node && tries < 40; node = walker.nextNode()) {
      const says = flat(node.data);
      if (!words.has(says) || !node.parentElement || !drawn(node.parentElement)) continue;
      tries++;
      let el = node.parentElement, selector = '';
      const same = [];
      for (let up = el; up && up !== document.body && same.length < 4 && flat(up.innerText) === says; up = up.parentElement) same.push(up);
      for (const one of same) if ((selector = own(one))) break;
      for (let up = (same[same.length - 1] || el).parentElement, n = 0; !selector && up && up !== document.body && n < 5; up = up.parentElement, n++) {
        const anchor = own(up);
        if (anchor) selector = anchor + ' ' + el.localName;
      }
      if (!selector || seen.has(selector)) continue;
      seen.add(selector);
      const others = [...document.querySelectorAll(selector)].filter(drawn).filter(m => flat(m.innerText) !== says).length;
      out.push({text: words.get(says), selector, others});
    }
    return out.sort((a, b) => a.others - b.others).filter((one, _, all) => one.others === 0 || all[0].others > 0)
      .map(({text, selector}) => ({text, selector}));
  }
  """#
}

/// What a page answered.
public struct PageReading: Equatable, Sendable {
  public struct Answer: Equatable, Sendable {
    public var had: Bool, has: Bool
    public init(had: Bool = false, has: Bool = false) { self.had = had; self.has = has }
  }
  /// One for each question, in order.
  public var answers: [Answer]
  /// A text box in the page holds something not sent.
  public var hasDraft: Bool
  /// It has one-line fields with something in them, or a frame or a part of its own that can't be read: with something typed in the
  /// page, that may be there.
  public var hasFields: Bool

  public init(_ answers: [Answer], hasDraft: Bool = false, hasFields: Bool = false) {
    self.answers = answers; self.hasDraft = hasDraft; self.hasFields = hasFields
  }

  /// `script`'s answer; nil when it isn't one for `count` questions.
  public init?(_ value: Any?, count: Int) {
    guard let object = value as? [String: Any], let answers = object["answers"] as? [[Bool]], answers.count == count,
          answers.allSatisfy({ $0.count == 2 }), let hasDraft = object["draft"] as? Bool, let hasFields = object["fields"] as? Bool else { return nil }
    self.init(answers.map { Answer(had: $0[0], has: $0[1]) }, hasDraft: hasDraft, hasFields: hasFields)
  }

  /// Reads the page for `questions`, from Dew's isolated world; the questions are data. A part is found by its role and
  /// name, exact and then as the start of a longer one, then by its selector, and counts when it's drawn. Words count
  /// whole, whatever their case, and only when every part found says them: a rule names one spot, not any of a list, nor a
  /// selector's whole article. A promise when a question has a fresh look, which gets 5 seconds; no plain answer from
  /// it leaves what the page says.
  public static func script(_ questions: [PageQuestion]) -> String {
    let json = (try? JSONSerialization.data(withJSONObject: questions.map(\.plan), options: [.sortedKeys]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    return "(\(questions.contains { $0.fresh != nil } ? asking : reading))(\(json))"
  }

  private static let reading = #"""
  questions => {
    \#(PageTweakNaming.source)
    const flat = s => String(s == null ? '' : s).replace(/\s+/g, ' ').trim().toLowerCase();
    const letter = /[\p{L}\p{N}]/u, unspaced = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}\p{Script=Lao}\p{Script=Khmer}\p{Script=Myanmar}]/u;
    // Two letters side by side are one word, but not in writing without spaces.
    const joined = (a, b) => letter.test(a || '') && letter.test(b || '') && !unspaced.test(a) && !unspaced.test(b);
    const says = (text, words) => words.some(word => {
      for (let at = text.indexOf(word); at >= 0; at = text.indexOf(word, at + 1)) {
        if (!joined(text[at - 1], word[0]) && !joined(word[word.length - 1], text[at + word.length])) return true;
      }
      return false;
    });
    const drawn = el => el.getClientRects().length > 0 && getComputedStyle(el).visibility === 'visible';
    const parts = part => {
      const want = part.role && tweakFlat(part.name);
      if (want) {
        const named = [...document.querySelectorAll(tweakCandidates(part.role))].filter(el => tweakRoleOf(el) === part.role)
          .map(el => [el, tweakNameOf(el, part.role)]).filter(([el, name]) => name.startsWith(want) && drawn(el));
        const exact = named.filter(([, name]) => name === want);
        const hits = exact.length ? exact : named.filter(([, name]) => !joined(want[want.length - 1], name[want.length]));
        if (hits.length) return hits.map(([el]) => el);
      }
      return part.selector ? [...document.querySelectorAll(part.selector)].slice(0, 200).filter(drawn) : [];
    };
    let all, rough;
    // What's drawn is read (a layout) only when the words are somewhere in the document at all.
    const shows = words => {
      const body = document.body;
      if (!body) return false;
      rough ??= body.textContent.replace(/\s+/g, '').toLowerCase();
      return words.some(word => rough.includes(word.replace(/ /g, ''))) && says(all ??= flat(body.innerText), words);
    };
    const meets = condition => {
      if (!condition) return false;
      if (!condition.part) return shows(condition.text);
      const found = parts(condition.part);
      if (!condition.text.length) return found.length > 0;
      const texts = found.map(el => flat(el.innerText ?? el.textContent));
      return texts.length > 0 && texts.every(text => (condition.part.role || text.length <= 300) && says(text, condition.text));
    };
    // A site's own elements can keep their boxes in a tree of their own.
    const trees = [document];
    let shut = false;
    const roomy = el => { const box = el.getBoundingClientRect(); return box.width > 50 && box.height > 20 && drawn(el); };
    for (const tree of trees) {
      for (const el of tree.querySelectorAll('*')) {
        if (el.shadowRoot) trees.push(el.shadowRoot);
        // One that shows something and has nothing in it: its tree is closed to us.
        else if (el.localName.includes('-') && !el.childElementCount && !el.textContent.trim() && roomy(el)) shut = true;
      }
    }
    const every = selector => trees.flatMap(tree => [...tree.querySelectorAll(selector)]);
    const boxes = every('textarea, [contenteditable=""], [contenteditable="true"], [contenteditable="plaintext-only"]');
    const draft = boxes.some(box => {
      const area = box.tagName === 'TEXTAREA';
      return !!(area ? box.value : box.textContent).trim()
        && (box.getClientRects().length > 0 || (area && box.value !== box.defaultValue));
    });
    const plain = ['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'hidden', 'range', 'color'];
    const fields = shut || every('input').some(el => !plain.includes(el.type) && el.value && el.getClientRects().length > 0)
      || every('iframe').some(roomy);
    const answers = questions.map(q => { try { return [meets(q.had), meets(q.has)]; } catch (e) { return [false, false]; } });
    return {answers, draft, fields};
  }
  """#

  private static let asking = #"""
  async questions => {
    const page = (\#(reading))(questions);
    const flat = s => String(s == null ? '' : s).replace(/\s+/g, ' ').trim().toLowerCase();
    await Promise.all(questions.map(async (q, i) => {
      if (!q.fresh || page.answers[i][1]) return;
      try {
        const answer = await fetch(q.fresh.path, {headers: {'X-Requested-With': 'XMLHttpRequest'}, credentials: 'same-origin',
                                                  redirect: 'error', signal: AbortSignal.timeout(5000)});
        if (!answer.ok) return;
        const parts = new DOMParser().parseFromString(await answer.text(), 'text/html').querySelectorAll(q.fresh.within);
        const said = new Set([...parts].map(el => flat(el.textContent)));
        if (said.size === 1 && q.has.text.includes([...said][0])) page.answers[i] = [false, true];
      } catch (e) {}
    }));
    return page;
  }
  """#
}
