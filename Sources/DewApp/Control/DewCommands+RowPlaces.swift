import DewCore

/// Where the snapshot's items sit among rows of one shape (a table's rows, a list's cards), for its short form
/// (`DewSnapshot+Rows`): the page's own structure says which cell of which row an item is, blank cells included, which a
/// flat list of words can't. Nothing here looks at class names' meaning, words or the site.
extension DewCommands {
  /// For the snapshot's walk (`snapshotScript`): `rowsIn` finds the rows among an element's children, `push` keeps an
  /// item with its places (`g`: group, row, column, the outermost first), whether it goes on the line of the one before
  /// it (`j`: no block started between them) and whether it starts a table's row said as lines (`s`). `leadsOn`: controls
  /// the page itself marks as the way to the next page.
  ///
  /// A table's rows are placed only where the table's own grid, merged cells counted, says which heading is over each
  /// value and the page draws them so (`planOf`). A row that fits no heading (a merged cell, a missing one, a note over the
  /// whole width, a total made of headings) isn't placed: it stays lines. Row -1 is headings (their words are the
  /// columns'), -2 what else is above the rows (a row of filters, a note): said on a line of its own.
  static let rowPlaces = #"""
    const groups = [], plans = new WeakMap(), MIN_ROWS = 5;
    let apart = true, startsRow = false, pendingRows = [];
    const TABLES = 'table, [role=table], [role=grid], [role=treegrid]';
    const CELLS = 'td, th, [role=cell], [role=gridcell], [role=columnheader], [role=rowheader]';
    const TYPED = 'input:not([type=hidden]), select, textarea, [contenteditable=""], [contenteditable=true], [role=textbox], [role=searchbox], [role=combobox], [role=listbox], [role=spinbutton], [role=slider]';
    const isRow = e => e.tagName === 'TR' ? !/^(presentation|none)$/.test(e.getAttribute('role') || '') : e.getAttribute('role') === 'row';
    const isCell = e => /^(TD|TH)$/.test(e.tagName) || /^(cell|gridcell|columnheader|rowheader)$/.test(e.getAttribute('role') || '');
    const isHeading = e => e.tagName === 'TH' ? !/^(rowheader|cell|gridcell)$/.test(e.getAttribute('role') || '') && !/^row/.test(e.getAttribute('scope') || '') : e.getAttribute('role') === 'columnheader';
    const above = e => e.assignedSlot || e.parentElement || (e.getRootNode && e.getRootNode().host) || null;
    const newGroup = of => { groups.push({ of, heads: [], cells: new Map(), cols: new Map(), n: 0 }); return groups.length - 1; };
    const sizeSaid = (el, name) => { const n = +(el.getAttribute(name) || 0); return Number.isInteger(n) && n > 0 ? n : 0; };
    // The words the walk would say of `el`, its fields' own left out: never ones that don't show, masked ones as dots.
    const shownWords = el => {
      const parts = [], seen = e => e.checkVisibility ? e.checkVisibility({ opacityProperty: true, visibilityProperty: true }) : true;
      for (let p = el; p; p = p.parentElement) {
        const s = styleOf(p), r = p.getBoundingClientRect();
        if ((s.overflowX !== 'visible' || s.overflowY !== 'visible') && !sized(r) && s.display !== 'contents') return '';
        if (p.matches(TABLES)) break;
      }
      const walk = e => {
        if (SKIP.has(e.tagName) || e !== el && e.matches(TYPED)) return;
        const s = styleOf(e), r = e.getBoundingClientRect(), box = s.display !== 'contents';
        if (s.display === 'none' || s.contentVisibility === 'hidden' || parseFloat(s.opacity) === 0) return;
        if (box && (s.overflowX !== 'visible' || s.overflowY !== 'visible') && !sized(r)) return;
        const shows = !box || s.visibility === 'visible' && sized(r) && onPage(e, r), block = !s.display.startsWith('inline');
        if (block) parts.push(' ');
        for (const k of kids(e)) {
          if (k.nodeType === 1) walk(k);
          else if (k.nodeType === 3 && shows) parts.push(maskedStyle(s) && /\S/.test(k.data) ? '••••' : k.data);
        }
        if (block || e.tagName === 'BR') parts.push(' ');
      };
      if (seen(el)) walk(el);
      return wordsOf(parts.join(''));
    };
    // A table's rows with each cell's place in its grid, as the page draws it: what isn't displayed takes no room, a cell
    // merged with ones below it holds its columns there to the end of its section.
    const gridOf = table => {
      const rows = [];
      let section = null, held = [];
      for (const el of table.querySelectorAll('tr, [role=row]')) {
        if (!isRow(el) || el.closest(TABLES) !== table || el.checkVisibility && !el.checkVisibility()) continue;
        const at = el.tagName === 'TR' ? el.parentElement : table;
        if (at !== section) { section = at; held = []; }
        const own = el.tagName === 'TR' ? [...el.children].filter(isCell) : [...el.querySelectorAll(CELLS)].filter(x => x.closest('tr, [role=row]') === el);
        const row = { el, cells: [], covered: held.some(n => n > 0), head: at.tagName === 'THEAD', width: held.length };
        let c = 0;
        for (const x of own) {
          if (styleOf(x).display === 'none') continue;
          while (held[c] > 0) c++;
          const said = sizeSaid(x, 'aria-colindex'), html = /^(TD|TH)$/.test(x.tagName);
          if (said) c = said - 1;
          const w = html ? x.colSpan : sizeSaid(x, 'aria-colspan') || 1, h = html ? x.rowSpan || Infinity : sizeSaid(x, 'aria-rowspan') || 1;
          row.cells.push({ el: x, at: c, w, h });
          c += w;
        }
        row.width = Math.max(row.width, c);
        held = held.map(n => Math.max(0, n - 1));
        for (const x of row.cells) for (let i = x.at; i < x.at + x.w; i++) held[i] = Math.max(held[i] || 0, x.h - 1);
        for (let i = 0; i < held.length; i++) held[i] = held[i] || 0;
        while (held.length && !held[held.length - 1]) held.pop();
        rows.push(row);
      }
      return rows;
    };
    // The headings over each column of a grid's heading rows: every one above it, the uppermost first.
    const headingsOf = rows => {
      const over = [];
      for (const row of rows) for (const x of row.cells) {
        const text = shownWords(x.el);
        for (let i = x.at; text && i < x.at + x.w; i++) (over[i] = over[i] || []).push({ el: x.el, text });
      }
      return over;
    };
    const labelAt = (over, i) => (over[i] || []).map(h => h.text).join(' ');
    // Drawn one above the other: at least half of the narrower one.
    const lined = (a, b) => Math.min(a.right, b.right) - Math.max(a.left, b.left) >= Math.min(a.width, b.width) / 2;
    // Which group and row each of a table's rows is (`rows`: none for one that stays lines), and its cells' columns.
    const planOf = table => {
      const plan = { rows: new Map(), columns: new Map() }, all = gridOf(table), of = sizeSaid(table, 'aria-rowcount');
      const width = Math.max(0, ...all.map(r => r.width));
      const wide = row => row.cells.length === 1 && width > 1 && row.cells[0].w >= width;
      const isHead = row => row.head || row.cells.length > 1 && row.cells.every(x => isHeading(x.el));
      const filters = row => { const typed = row.cells.filter(x => x.el.querySelector(TYPED)).length; return typed > 1 && typed * 2 >= row.cells.filter(x => /\S/.test(x.el.textContent) || x.el.querySelector(TYPED)).length; };
      // One row of fields among rows without: it filters them.
      const filter = all.filter(filters).length === 1;
      // Parts: heading rows, then the rows under them.
      const parts = [];
      let part = null;
      for (const row of all) {
        if (!row.cells.length) continue;
        const head = isHead(row);
        if (!part || head && !wide(row) && part.body.length) parts.push(part = { heads: [], others: [], body: [] });
        if (part.body.length) { part.body.push(row); continue; }
        if (head) (wide(row) || filters(row) ? part.others : part.heads).push(row);
        else if (wide(row) || filter && filters(row)) part.others.push(row);
        else part.body.push(row);
      }
      let first = null;
      parts.forEach((part, n) => {
        const over = headingsOf(part.heads), labels = [...over.keys()].map(i => labelAt(over, i));
        // A second set of headings lower down is one only when it says the first's again; else it may as well be a total.
        const same = [...labels].sort().join('\n');
        if (n === 0) first = same; else if (same !== first || !same) return;
        if (labels.some(l => l.length > MOST)) return;
        const boxes = over.map(hs => hs && hs[hs.length - 1].el.getBoundingClientRect());
        const shapeOf = row => row.covered || row.cells.some(x => x.h > 1) ? '' : row.cells.map(x => x.at + ':' + x.w).join(' ');
        const count = new Map();
        for (const row of part.body) { const s = shapeOf(row); if (s) count.set(s, (count.get(s) || 0) + 1); }
        const [most] = [...count].reduce((a, b) => b[1] > a[1] ? b : a, ['', 0]);
        const fits = row => shapeOf(row) === most && row.cells.every(x => {
          const box = x.el.getBoundingClientRect();
          for (let i = x.at; i < x.at + x.w; i++) if (labels[i] !== labels[x.at] || boxes[i] && (sized(box) ? !lined(boxes[i], box) : /\S/.test(x.el.textContent))) return false;
          return true;
        });
        const rows = most ? part.body.filter(fits) : [];
        if (rows.length < \#(DewSnapshot.rowsLeast)) return;
        const g = newGroup(of);
        groups[g].heads = over;
        for (const row of part.heads) plan.rows.set(row.el, { g, r: -1, el: row.el });
        for (const row of part.others) plan.rows.set(row.el, { g, r: -2, el: row.el });
        for (const row of rows) {
          plan.rows.set(row.el, { g, r: groups[g].n++, el: row.el });
          for (const x of row.cells) plan.columns.set(x.el, x.at);
        }
      });
      return plan;
    };
    // An item's column in a row: the way down to it from the row, the same in each row of one shape. The item's own step has
    // every class it carries: two prices side by side often differ only there.
    const columnIn = (row, el) => {
      const steps = [], group = groups[row.g];
      let cell;
      for (let e = el, i = 0; e && e !== row.el && i < 60; e = above(e), i++) {
        const at = row.columns && row.columns.get(e);
        if (at !== undefined) { cell = at; steps.push('cell' + at); continue; }
        const names = (e.getAttribute('class') || '').trim().split(/\s+/);
        steps.push(e.tagName + '.' + (e === el ? names.join('.') : names[0]) + (isCell(e) ? [...e.parentElement.children].indexOf(e) : ''));
      }
      const way = steps.reverse().join('>');
      if (!group.cols.has(way)) { if (cell !== undefined) group.cells.set(group.cols.size, cell); group.cols.set(way, group.cols.size); }
      return group.cols.get(way);
    };
    // Words of a row that aren't listed (too many on the page): from its row on, a blank cell says nothing.
    const losing = rows => { for (const row of rows || []) if (row.r >= 0 && groups[row.g].lost === undefined) groups[row.g].lost = row.r; };
    // What a run of words flows in: it can start in any piece of it (a price that's struck out in some rows only).
    const blockOf = (el, top) => { let e = el; while (e && e !== top && styleOf(e).display.startsWith('inline')) e = above(e); return e || el; };
    // A group as it's answered: how many rows the page says it has, which of the table's cells each column is in, and the
    // heading over each cell. One over several cells is said of those with something in them.
    const saidGroup = g => {
      const used = new Set(g.cells.values()), heads = [];
      for (const [i, hs] of g.heads.entries()) {
        if (!hs || !hs.length) continue;
        const under = hs[hs.length - 1].el, others = [...g.heads.keys()].filter(k => k !== i && g.heads[k] && g.heads[k].length && g.heads[k][g.heads[k].length - 1].el === under);
        if (used.has(i) || !others.some(k => used.has(k) || k < i)) heads.push([i, labelAt(g.heads, i)]);
      }
      return { of: g.of || undefined, lost: g.lost, heads: heads.length ? heads : undefined, cells: g.cells.size ? [...g.cells] : undefined };
    };
    const rowsIn = (node, kids, c) => {
      if (node.nodeType !== 1) return null;
      const table = node.closest && node.closest(TABLES);
      const list = [...kids].filter(k => k.nodeType === 1 && !SKIP.has(k.tagName) && !/^(BR|HR|WBR)$/.test(k.tagName));
      if (table && list.some(isRow)) {
        if (!plans.has(table)) plans.set(table, planOf(table));
        const plan = plans.get(table);
        // A row that isn't placed is still a row: its words start a line.
        return k => !isRow(k) ? null : { ...plan.rows.get(k), columns: plan.columns, table: true };
      }
      if (list.length < MIN_ROWS || (node.tagName === 'TR' || isRow(node))) return null;
      const shape = e => e.tagName + '|' + (e.getAttribute('role') || '');
      const count = new Map();
      for (const e of list) count.set(shape(e), (count.get(shape(e)) || 0) + 1);
      const [most, n] = [...count].reduce((a, b) => b[1] > a[1] ? b : a);
      if (n < MIN_ROWS || n * 2 <= list.length || /^(P|H[1-6]|PRE|BLOCKQUOTE)\|$/.test(most)) return null;
      // Words with marked-up pieces in them (prose, code) aren't rows.
      if ([...kids].some(k => k.nodeType === 3 && /[^\s|·•,/]/.test(k.data))) return null;
      const first = list.find(e => shape(e) === most);
      if (/^inline$/.test(styleOf(first).display) && !/^(A|BUTTON|LABEL)$/.test(first.tagName)) return null;
      const g = newGroup(sizeSaid(first, 'aria-setsize'));
      return k => shape(k) === most && !SKIP.has(k.tagName) ? { g, r: groups[g].n++, el: k } : null;
    };
    const push = (item, el, rows) => {
      if (!apart) item.j = 1;
      if (startsRow) item.s = 1;
      apart = startsRow = false;
      if (el && rows && rows.length) item.g = rows.map(row => [row.g, row.r, row.r < 0 ? 0 : columnIn(row, item.k === 't' ? blockOf(el, row.el) : el)]);
      items.push(item);
    };
    // The way to the next page, as the page marks it: rel=next, or the number after the current one.
    const leadsOn = new Set(document.querySelectorAll('a[rel~=next], button[rel~=next]'));
    for (const at of document.querySelectorAll('[aria-current=page], [aria-current=true]')) {
      const n = /^\s*(\d{1,5})\s*$/.exec(at.textContent), list = n && at.closest('nav, ul, ol, [role=navigation], [role=list]');
      const next = list && [...list.querySelectorAll('a, button')].find(e => e.textContent.trim() === String(+n[1] + 1));
      if (next) leadsOn.add(next);
    }
    """#
}
