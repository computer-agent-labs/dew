import Foundation
import JavaScriptCore

/// What an extension's rules become before WebKit gets them, where WebKit would read them more widely than Chromium.
///
/// Beside a `regexFilter`, WebKit drops a rule's `requestDomains`: the rule applies on every site its regex matches (a
/// blocker's "any address on these sites" rule, `^https?://.*`, sends every page to its block page). The list holds
/// alone or beside an unanchored `urlFilter` (beside an anchored one, `|http`, the rule never matches), and the other
/// site and page conditions (`excludedRequestDomains`, `initiatorDomains`, `excludedInitiatorDomains`) hold, with a
/// regex or without, for a page or request at a named host. So each rule with a regex and `requestDomains` is, in order:
/// - **folded** when it has one site (`foldLimit`): the site goes into the regex's host part, so the regex names it
///   (only when the site fits the regex's own host pattern, so it never gets wider; a regex for any address becomes
///   that site's addresses, a redirect still copying the whole address).
/// - **split** when it has up to `splitPerRule` sites: one rule per site, each that site folded in (ids clear of the
///   list's, the same at every apply), while the list gains at most `splitPerList` rules; over either, left out.
/// - **rewritten** when its regex matches any address (`^https?://.*`, `^https?://`, `.*`) on more sites: the list stays,
///   the regex goes; a redirect that copied the address (`regexSubstitution`) goes to the same page without it.
/// - **kept** when its regex names its site itself (`^https://tracker\.example\.com/`): the list only narrowed it.
/// - **left out** otherwise: kept, it would act on every site.
/// WebKit's regexes have no `a|b`, so sites are never folded into one regex. A fold is safe by its shape: one site,
/// escaped, put into the rule's own regex (WebKit matches such a fold as Chromium does). A regex WebKit's own check
/// refuses (`unsupported`) is never written: the rule goes the next way. The check only catches refusals: WebKit drops a
/// static rule whose regex it refuses without a word (its ruleset compiles), and a regex it accepts can still differ
/// from Chromium's reading, so a fold never adds more than the one site.
///
/// The same source runs in the relay (the WebKit copy's background, for dynamic and session rules, where WebKit's
/// `isRegexSupported` checks the regexes it folded) and here, over a rule file of the clone (static rules), in
/// JavaScriptCore; the host checks the regexes it folded there with WebKit (`WebKitExtensionClone.guardRules`).
public enum WebKitRuleGuard {
  /// The most domains folded into one regex: one, as WebKit's regexes have no alternation (`a|b`): a rule with one drops
  /// without a word.
  public static let foldLimit = 1
  /// The most sites a rule is split into (one rule each), and the most rules splits add to one list (a rule file, an
  /// extension's dynamic or session rules): a long list would cost WebKit a rule per site (DuckDuckGo's would be some
  /// 267,000).
  public static let splitPerRule = 50, splitPerList = 1000

  /// `dewRuleGuard.guard(rules, limit, unsupported, { perRule, perList })`: `{ rules, changed, report: { lowered, rewritten,
  /// folded, split, splitRules, kept, leftOut, overCap, notes, regexes, leftOutIds, splits } }`, `rules` the ones WebKit
  /// gets (in order, left-out ones gone, split ones in their pieces' place), `notes` the first 50 changes (`{ id, kind,
  /// why }`), `regexes` every regex it folded, `leftOutIds` the ids left out and `splits` each split rule's id with its
  /// pieces' (`{ id, ids }`). `unsupported` is an object keyed by regexes not to write. Every rule's regex is lowered into
  /// WebKit's subset first where that's exact (`lowered`; `dewRuleGuard.lower(regex, substitution)`).
  /// `dewRuleGuard.one(rule, limit, unsupported, perRule)`: `{ kind, rule, rules, why }` for one rule (`kind` none,
  /// rewritten, folded, split (its pieces in `rules`, ids unset), kept, leftOut).
  public static let source = #"""
    var dewRuleGuard = (function () {
      var esc = function (s) { return s.replace(/[.*+?^${}()|[\]\\\/]/g, '\\$&'); };
      // The regex with `\/` read as `/` (the same pattern either way).
      var plain = function (s) { return s.replace(/\\\//g, '/'); };
      var nonEmpty = function (a) { return Array.isArray(a) && a.length > 0; };
      // Capturing groups in a pattern: an unescaped `(` not followed by `?`.
      var groups = function (s) {
        var n = 0, inClass = false;
        for (var i = 0; i < s.length; i++) {
          var c = s[i];
          if (c === '\\') { i++; continue; }
          if (inClass) { if (c === ']') inClass = false; continue; }
          if (c === '[') inClass = true;
          else if (c === '(' && s[i + 1] !== '?') n++;
        }
        return n;
      };
      // `^scheme://host rest`: the host part runs to the first `/` outside brackets and groups.
      var split = function (regex) {
        var m = /^(\^?)((?:\(?(?:https\?|https|http|\[a-z\]\+|\[a-z-\]\+|\[\^:\]\+|\[\^:\/\]\+|\[a-z0-9-\]\+|wss\?)\)?)):\/\//.exec(regex);
        if (!m) return null;
        var start = m[0].length, depth = 0, inClass = false, i = start;
        for (; i < regex.length; i++) {
          var c = regex[i];
          if (c === '\\') { i++; continue; }
          if (inClass) { if (c === ']') inClass = false; continue; }
          if (c === '[') inClass = true;
          else if (c === '(') depth++;
          else if (c === ')') depth--;
          else if (c === '/' && depth === 0) break;
          else if (c === '$' && depth === 0 && i === regex.length - 1) break;
        }
        return { anchored: m[1] === '^', scheme: m[2], host: regex.slice(start, i), rest: regex.slice(i) };
      };
      var matchAll = /^\^?(?:(https\?|https|http|\[a-z\]\+|\[a-z-\]\+|\[\^:\]\+):\/\/)?(?:\.[*+]\??)?\$?$/;
      // The urlFilter that keeps a match-all regex's scheme: `^https?://` any http(s) address, `^https://` only https.
      var schemeFilter = function (scheme) {
        if (scheme === 'https?') return '|http';
        if (scheme === 'https' || scheme === 'http') return '|' + scheme + ':';
        return null;
      };
      // Whether the regex names its site: anchored, its host part ends in two literal labels, and something after it
      // (a `/` or the end, `$`) bounds the host. Else, kept as it is on WebKit (which ignores the site list), it would
      // also match a longer host (`site.com.evil.net`) or, unanchored, the name anywhere in an address.
      var namesSite = function (parts) {
        if (!parts || !parts.anchored || parts.rest === '') return false;
        return /(?:^|\\\.|\.|\)\??|\()([A-Za-z0-9-]+)\\\.([A-Za-z0-9-]{2,})(?:\(:[^)]*\)\??)?$/.test(parts.host)
          && !/^[A-Za-z0-9-]+$/.test(parts.host);
      };
      // Substitution references (`\1`…`\9`) moved by `shift` above `from`; null when one names a group in [from, to).
      var renumber = function (substitution, from, to, shift) {
        var broken = false;
        var out = substitution.replace(/\\([0-9])/g, function (all, d) {
          var n = +d;
          if (n === 0 || n <= from) return all;
          if (n <= to) { broken = true; return all; }
          var m = n + shift;
          if (m > 9) { broken = true; return all; }
          return '\\' + m;
        });
        return broken ? null : out;
      };
      var fold = function (rule, regex, domains) {
        var redirect = rule.action && rule.action.redirect;
        var substitution = redirect && typeof redirect.regexSubstitution === 'string' ? redirect.regexSubstitution : null;
        var list = '(' + domains.map(esc).join('|') + ')';
        var parts = split(regex);
        // Unanchored: `prefixed` (in `one`).
        if (!parts) return null;
        // Every domain (and a subdomain of it) must fit the regex's own host pattern, so the fold is never wider.
        var hostTest;
        try { hostTest = new RegExp('^(?:' + parts.host + ')$', rule.condition.isUrlFilterCaseSensitive ? '' : 'i'); } catch (e) { return null; }
        if (!domains.every(function (d) { return hostTest.test(d); })) return null;
        var subdomains = domains.every(function (d) { return hostTest.test('x0.' + d); });
        var before = groups(parts.scheme), inHost = groups(parts.host);
        var added = (subdomains ? 1 : 0) + 2;
        if (substitution !== null) {
          if (!parts.anchored && /\\0/.test(substitution)) return null;
          // A regex that ends with its host matches only the scheme and host, so `\0` copies only those, where the fold's
          // would copy the path and query too.
          if (parts.rest === '' && /\\0/.test(substitution)) return null;
          substitution = renumber(substitution, before, before + inHost, added - inHost);
          if (substitution === null) return null;
        }
        return {
          // A regex that ends with its host ends there in the fold too: else `site.com` would match `site.com.evil.net`.
          regex: '^' + parts.scheme + '://' + (subdomains ? '([^/?#:]*\\.)?' : '') + list + '(:[0-9]+)?'
            + (parts.rest === '' ? '([/?#].*)?$' : parts.rest),
          substitution: substitution
        };
      };
      var copy = function (rule) { return JSON.parse(JSON.stringify(rule)); };
      // `splitLimit`: the most sites a rule is split into, one fold each (WebKit's regexes have no `a|b`).
      var one = function (rule, limit, unsupported, splitLimit) {
        if (splitLimit === undefined) splitLimit = 50;
        var condition = rule && rule.condition;
        if (!condition || typeof condition.regexFilter !== 'string' || !nonEmpty(condition.requestDomains)) return { kind: 'none', rule: rule };
        // A regex WebKit's own check refused (`unsupported`, by the regex): never written.
        var allowed = function (regex) { return !(unsupported && Object.prototype.hasOwnProperty.call(unsupported, regex)); };
        var regex = plain(condition.regexFilter);
        var redirect = rule.action && rule.action.redirect;
        var substitution = redirect && typeof redirect.regexSubstitution === 'string' ? redirect.regexSubstitution : null;
        var domains = condition.requestDomains;
        // Each site's rule: its regex for that site alone (null when it can't be), the rule otherwise the same.
        var all = matchAll.exec(regex);
        // With `\0`, only a regex that matches the whole address (`.*` or `.+` to its end, or a `$`): one that stops
        // sooner (`^https://`, `^https?://.*?`) copies less than the address, which no site-held rewrite keeps.
        var anyAddress = all && !(substitution !== null && /\\[1-9]/.test(substitution))
          && !(substitution !== null && /\\0/.test(substitution) && !/\.[*+]\$?$|\$$/.test(regex));
        // A regex with no `scheme://` start (a path, a file name; `^.*` first counts as none): the site put before it,
        // the regex then matching after the site's host (in Chromium it could also match inside the scheme or host:
        // never wider). One that starts with `/` follows the host or a path; any other, a `/`, `?` or `#` and anything,
        // so it never runs on from the site's name into another host. Its groups move up by the prefix's, in the
        // substitution too.
        var prefixed = function (site) {
          // Not an anchored regex, nor one with `a|b` (its other side would go unprefixed; WebKit has none anyway), nor a
          // substitution copying the whole match (`\0` would then copy the prefix's part too).
          var tail = regex.replace(/^\^\.\*\??/, '');
          if (tail.charAt(0) === '^' || split(tail) || /(^|[^\\])\|/.test(tail)) return null;
          if (substitution !== null && /\\0/.test(substitution)) return null;
          var slash = /^(\\\/|\/)/.test(tail);
          var head = '^[a-z]+://([^/?#:]*\\.)?' + esc(site) + '(:[0-9]+)?' + (slash ? '(/.*)?' : '[/?#].*');
          var sub = substitution === null ? null : renumber(substitution, 0, 0, slash ? 3 : 2);
          if (substitution !== null && sub === null) return null;
          return { regex: head + tail, substitution: sub };
        };
        var forSite = function (site) {
          var f = anyAddress
            ? { regex: '^' + (all[1] || '[a-z]+') + '://([^/?#:]*\\.)?' + esc(site) + '(:[0-9]+)?([/?#].*)?$', substitution: substitution }
            : fold(rule, regex, [site]) || prefixed(site);
          if (!f || !allowed(f.regex)) return null;
          var r1 = copy(rule);
          r1.condition.regexFilter = f.regex;
          delete r1.condition.requestDomains;
          if (f.substitution !== null) r1.action.redirect.regexSubstitution = f.substitution;
          return r1;
        };
        if (domains.length <= limit) {
          var o = forSite(domains[0]);
          if (o) return { kind: 'folded', rule: o, why: 'its site folded into its regex' };
        } else if (domains.length <= splitLimit) {
          // A few sites: one rule each (ids from `guard`). Every piece or none.
          var pieces = [];
          for (var k = 0; k < domains.length && pieces; k++) {
            var piece = forSite(domains[k]);
            if (piece) pieces.push(piece); else pieces = null;
          }
          if (pieces) return { kind: 'split', rule: null, rules: pieces, why: 'split into ' + pieces.length + ' rules, one site each' };
        }
        // Any address on more sites: the list alone (WebKit holds it without a regex or an anchored urlFilter), a
        // redirect that copied the address going to the same page without it.
        if (anyAddress) {
          var out = copy(rule);
          delete out.condition.regexFilter;
          // `https://` only: kept as an unanchored filter (an anchored one beside the list never matches on WebKit).
          if (all[1] === 'https' || all[1] === 'http') out.condition.urlFilter = all[1] + '://';
          if (substitution !== null) out.action.redirect = { url: substitution.replace(/\\0/g, '') };
          return { kind: 'rewritten', rule: out, why: 'matches any address on ' + domains.length + ' sites: its list kept, its regex dropped' };
        }
        if (namesSite(split(regex))) return { kind: 'kept', rule: rule, why: 'its regex names its site' };
        return { kind: 'leftOut', rule: null, why: 'its regex matches on any site and WebKit ignores its ' + domains.length + ' sites' };
      };
      // A split piece's id: from its rule's (the same rules split the same way at every apply, so WebKit's record of
      // what it holds stays right), clear of the list's own ids and of the relay's two.
      var pieceId = function (used, from, index, splitLimit) {
        var id = 1000000000 + (from * splitLimit + index) % 1100000000;
        while (used[id] || id === 2147483646 || id === 2147483645 || id > 2147483000) id = id > 2147483000 ? 1000000000 : id + 1;
        used[id] = true;
        return id;
      };
      // A regex lowered into what WebKit's rule compiler takes, where the rewrite is exact: `{n,m}` as copies (the extra
      // ones optional), `\d` and `\w` as classes, `(?:…)` as a group (the substitution's numbers moved to match), `a|b`
      // of single characters as a class, and a last group `(x.*|y.*|$)` as `([xy].*)?$`. Anything else (`\b`, other
      // `a|b`, a repeated capturing group, a lazy quantifier or a reshaped group a substitution copies) leaves it as it
      // is: null. `{ regex, substitution }` when it changed.
      var lower = function (src, substitution) {
        var MAX = 40, i = 0, lazy = false;
        var fail = function (why) { throw new Error(why); };
        var escapes = { d: '[0-9]', w: '[A-Za-z0-9_]', D: '[^0-9]', W: '[^A-Za-z0-9_]' };
        var seq = function (depth) {
          var alts = [[]];
          while (i < src.length) {
            var c = src[i], tokens = alts[alts.length - 1], last = tokens.length ? tokens[tokens.length - 1] : null;
            if (c === ')') { if (depth === 0) fail('unbalanced'); break; }
            if (c === '|') { alts.push([]); i++; continue; }
            if (c === '\\') {
              var d = src[i + 1];
              if (d === undefined) fail('escape');
              i += 2;
              if (escapes[d]) tokens.push({ t: 'class', text: escapes[d] });
              else if (/[A-Za-z0-9]/.test(d)) fail('escape');
              else tokens.push({ t: 'char', text: '\\' + d, ch: d });
              continue;
            }
            if (c === '[') {
              var j = i + 1, open = '[';
              if (src[j] === '^') { open = '[^'; j++; }
              var body = '';
              if (src[j] === ']') { body = '\\]'; j++; }
              while (j < src.length && src[j] !== ']') {
                if (src[j] === '\\') {
                  var e = src[j + 1];
                  if (e === 'd') body += '0-9';
                  else if (e === 'w') body += 'A-Za-z0-9_';
                  else if (e === undefined || /[A-Za-z0-9]/.test(e)) fail('class escape');
                  else body += '\\' + e;
                  j += 2;
                  continue;
                }
                if (src[j] === '[') fail('class in class');
                body += src[j];
                j++;
              }
              if (j >= src.length) fail('class');
              tokens.push({ t: 'class', text: open + body + ']' });
              i = j + 1;
              continue;
            }
            if (c === '(') {
              i++;
              var capturing = true;
              if (src[i] === '?') { if (src[i + 1] !== ':') fail('group'); capturing = false; i += 2; }
              var inner = seq(depth + 1);
              if (src[i] !== ')') fail('group');
              i++;
              tokens.push({ t: 'group', capturing: capturing, alts: inner });
              continue;
            }
            if (c === '*' || c === '+' || c === '?' || c === '{') {
              var m = c === '{' ? /^\{(\d+)(,(\d*))?\}/.exec(src.slice(i)) : null;
              if (c === '{' && !m) { tokens.push({ t: 'char', text: '\\{', ch: '{' }); i++; continue; }
              if (!last || last.t === 'anchor' || last.q || last.rep) fail('quantifier');
              if (m) {
                var n = +m[1];
                last.rep = [n, m[2] === undefined ? n : (m[3] === '' ? Infinity : +m[3])];
                i += m[0].length;
              } else {
                last.q = c;
                i++;
              }
              if (src[i] === '?') { lazy = true; i++; }
              continue;
            }
            if (c === '^' || c === '$') { tokens.push({ t: 'anchor', text: c }); i++; continue; }
            if (c === '.') { tokens.push({ t: 'dot', text: '.' }); i++; continue; }
            tokens.push({ t: 'char', text: c === ']' || c === '}' ? '\\' + c : c, ch: c });
            i++;
          }
          return alts;
        };
        // One character's class body, for an alternative that is a single character or class.
        var charOf = function (tokens) {
          if (tokens.length !== 1 || tokens[0].q || tokens[0].rep) return null;
          var t = tokens[0];
          if (t.t === 'char') return /[\]\\^-]/.test(t.ch) ? '\\' + t.ch : t.ch;
          if (t.t === 'class' && t.text.indexOf('[^') !== 0) return t.text.slice(1, -1);
          return null;
        };
        var OPEN = '\u0001', CLOSE = '\u0002', reshaped = [];
        var emitAlts = function (alts, isLast) {
          if (alts.length === 1) return emitSeq(alts[0], isLast);
          var chars = alts.map(charOf);
          if (chars.some(function (x) { return x === null; })) fail('alternation');
          return '[' + chars.join('') + ']';
        };
        var emitSeq = function (tokens, isLast) {
          var out = '';
          tokens.forEach(function (tok, k) {
            var last = isLast && k === tokens.length - 1;
            var mark = tok.t === 'group' && tok.capturing ? OPEN + (tok.index = ++groupIndex) + CLOSE : '';
            var text;
            if (tok.t === 'group') {
              var alts = tok.alts;
              var end = -1;
              alts.forEach(function (a, x) { if (a.length === 1 && a[0].t === 'anchor' && a[0].text === '$' && !a[0].q && !a[0].rep) end = x; });
              if (alts.length > 1 && end >= 0 && last && !tok.q && !tok.rep) {
                var chars = alts.filter(function (a, x) { return x !== end; }).map(function (a) {
                  return a.length === 2 && a[1].t === 'dot' && a[1].q === '*' && !a[1].rep ? charOf([a[0]]) : charOf(a);
                });
                if (chars.every(function (x) { return x !== null; })) {
                  if (tok.capturing) reshaped.push(tok.index);
                  out += '(' + mark + '[' + chars.join('') + '].*)?$';
                  return;
                }
              }
              if (!tok.capturing && !tok.q && !tok.rep) { out += alts.length === 1 ? emitSeq(alts[0], last) : emitAlts(alts, false); return; }
              text = '(' + mark + emitAlts(alts, false) + ')';
            } else {
              text = tok.text;
            }
            if (tok.rep) {
              var n = tok.rep[0], max = tok.rep[1], optional = max === Infinity ? 0 : max - n;
              if (text.indexOf(OPEN) >= 0 && (n !== 1 || max !== 1)) fail('repeated capture');
              if (n + optional > MAX) fail('repeat');
              var piece = '';
              for (var x = 0; x < n; x++) piece += text;
              if (max === Infinity) piece += text + '*';
              else for (var y = 0; y < optional; y++) piece += text + '?';
              out += piece;
            } else {
              out += text + (tok.q || '');
            }
          });
          return out;
        };
        var groupIndex = 0, raw;
        try {
          var top = seq(0);
          if (i !== src.length) return null;
          raw = emitAlts(top, true);
        } catch (e) { return null; }
        // Groups numbered by their `(` in what was written; each original capturing group's new number.
        var map = {}, n2 = 0, regex = '', inClass = false;
        for (var p = 0; p < raw.length; p++) {
          var ch = raw[p];
          if (ch === '\\') { regex += ch + raw[p + 1]; p++; continue; }
          if (inClass) { if (ch === ']') inClass = false; regex += ch; continue; }
          if (ch === '[') { inClass = true; regex += ch; continue; }
          if (ch === '(') {
            n2++;
            if (raw[p + 1] === OPEN) { var q = raw.indexOf(CLOSE, p); map[+raw.slice(p + 2, q)] = n2; regex += '('; p = q; continue; }
          }
          regex += ch;
        }
        if (regex === src) return null;
        var sub = substitution;
        if (typeof sub === 'string' && /\\[1-9]/.test(sub)) {
          // What it copies must stay what it was: no lazy quantifier (a group could take a different part), no reshaped
          // group, and every number at 9 or under.
          if (lazy) return null;
          var bad = false;
          sub = sub.replace(/\\([0-9])/g, function (all, d) {
            if (d === '0') return all;
            var to = map[+d];
            if (!to || to > 9 || reshaped.indexOf(+d) >= 0) { bad = true; return all; }
            return '\\' + to;
          });
          if (bad) return null;
        }
        return { regex: regex, substitution: sub };
      };
      // What `lower` is for: `\d`, `\w`, `{n` or `a|b`, which WebKit refuses. A regex with none is left as it is (WebKit
      // takes `(?:…)` itself: it's rewritten only beside one of these).
      var lowerable = /\\[dwDW]|\{[0-9]|\|/;
      // `caps`: { perRule, perList } (sites a rule is split into; rules a list gains by splits). Over either: left out.
      var guardRules = function (rules, limit, unsupported, caps) {
        caps = caps || {};
        var perRule = caps.perRule === undefined ? 50 : caps.perRule, perList = caps.perList === undefined ? 1000 : caps.perList;
        var report = { lowered: 0, rewritten: 0, folded: 0, split: 0, splitRules: 0, kept: 0, leftOut: 0, overCap: 0, notes: [], regexes: [],
                       leftOutIds: [], splits: [] };
        var out = [], changed = false, used = {}, added = 0;
        for (var u = 0; u < rules.length; u++) if (rules[u] && typeof rules[u].id === 'number') used[rules[u].id] = true;
        for (var i = 0; i < rules.length; i++) {
          // First into WebKit's regex subset (`lower`), unless WebKit's check refused what that wrote.
          var rule = rules[i], c0 = rule && rule.condition;
          if (c0 && typeof c0.regexFilter === 'string' && lowerable.test(c0.regexFilter)) {
            var red = rule.action && rule.action.redirect;
            var lo = lower(c0.regexFilter, red && typeof red.regexSubstitution === 'string' ? red.regexSubstitution : null);
            if (lo && !(unsupported && Object.prototype.hasOwnProperty.call(unsupported, lo.regex))) {
              rule = copy(rule);
              rule.condition.regexFilter = lo.regex;
              if (typeof lo.substitution === 'string') rule.action.redirect.regexSubstitution = lo.substitution;
              report.lowered++;
              report.regexes.push(lo.regex);
              changed = true;
            }
          }
          var r = one(rule, limit, unsupported, perRule);
          if (r.kind === 'split' && added + r.rules.length - 1 > perList) {
            r = { kind: 'leftOut', rule: null, why: 'its ' + r.rules.length + ' sites would pass the cap on split rules' };
            report.overCap++;
          }
          if (r.kind !== 'none') {
            report[r.kind]++;
            if (report.notes.length < 50) report.notes.push({ id: rules[i] && rules[i].id, kind: r.kind, why: r.why });
          }
          if (r.kind === 'rewritten' || r.kind === 'folded' || r.kind === 'leftOut' || r.kind === 'split') changed = true;
          if (r.kind === 'folded') report.regexes.push(r.rule.condition.regexFilter);
          if (r.kind === 'leftOut') report.leftOutIds.push(rules[i] && rules[i].id);
          if (r.kind === 'split') {
            var ids = [];
            for (var j = 0; j < r.rules.length; j++) {
              r.rules[j].id = pieceId(used, rules[i].id, j, perRule);
              ids.push(r.rules[j].id);
              report.regexes.push(r.rules[j].condition.regexFilter);
              out.push(r.rules[j]);
            }
            added += r.rules.length - 1;
            report.splitRules += r.rules.length;
            report.splits.push({ id: rules[i].id, ids: ids });
            continue;
          }
          if (r.rule) out.push(r.rule);
        }
        return { rules: out, changed: changed, report: report };
      };
      return { one: one, guard: guardRules, lower: lower };
    })();
    """#

  public struct Outcome {
    /// The rule file WebKit gets, as JSON.
    public let data: Data
    /// Rules whose regex was lowered into WebKit's subset (`lower`).
    public let lowered: Int
    public let rewritten, folded, kept, leftOut: Int
    /// Rules split into one rule per site, and the rules that made.
    public let split, splitRules: Int
    /// The regexes it wrote, lowered or folded (for WebKit's own check).
    public let regexes: [String]
  }

  /// The rules in a rule file (`data`, a JSON array) as WebKit should get them: nil when none changes (or it can't be
  /// read).
  public static func guarded(_ data: Data, limit: Int = foldLimit, unsupported: Set<String> = []) -> Outcome? {
    // Most rule files have no rule this touches: skipped without parsing.
    guard data.range(of: Data("regexFilter".utf8)) != nil,
          let text = String(data: data, encoding: .utf8), let js = JSContext() else { return nil }
    js.evaluateScript(source)
    js.setObject(text, forKeyedSubscript: "dewRuleText" as NSString)
    js.setObject(Dictionary(uniqueKeysWithValues: unsupported.map { ($0, true) }), forKeyedSubscript: "dewUnsupported" as NSString)
    let caps = "{ perRule: \(splitPerRule), perList: \(splitPerList) }"
    guard let result = js.evaluateScript("JSON.stringify(dewRuleGuard.guard(JSON.parse(dewRuleText), \(limit), dewUnsupported, \(caps)))")?.toString(),
          let object = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any],
          object["changed"] as? Bool == true, let rules = object["rules"],
          let out = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
    let report = object["report"] as? [String: Any] ?? [:]
    return Outcome(data: out, lowered: report["lowered"] as? Int ?? 0, rewritten: report["rewritten"] as? Int ?? 0, folded: report["folded"] as? Int ?? 0,
                   kept: report["kept"] as? Int ?? 0, leftOut: report["leftOut"] as? Int ?? 0,
                   split: report["split"] as? Int ?? 0, splitRules: report["splitRules"] as? Int ?? 0,
                   regexes: report["regexes"] as? [String] ?? [])
  }
}
