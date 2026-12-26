/// Where the snapshot's items sit among rows of one shape (a table's rows, a list's cards), for its short form
/// (`DewSnapshot+Rows`): the page's own structure says which cell of which row an item is, blank cells included, which a
/// flat list of words can't. Nothing here looks at class names' meaning, words or the site.
extension DewCommands {
  /// For the snapshot's walk (`snapshotScript`): `rowsIn` finds the rows among an element's children, `push` keeps an
  /// item with its places (`g`: group, row, column, the outermost first) and whether it goes on the line of the one before
  /// it (`j`: no block started between them). `leadsOn`: controls the page itself marks as the way to the next page.
  static let rowPlaces = #"""
    const groups = [], tables = new WeakMap(), MIN_ROWS = 5;
    let apart = true, pendingRows = [];
    const TABLES = 'table, [role=table], [role=grid], [role=treegrid]';
    const isRow = e => e.tagName === 'TR' ? !/^(presentation|none)$/.test(e.getAttribute('role') || '') : e.getAttribute('role') === 'row';
    const isCell = e => /^(TD|TH)$/.test(e.tagName) || /^(cell|gridcell|columnheader|rowheader)$/.test(e.getAttribute('role') || '');
    const above = e => e.assignedSlot || e.parentElement || (e.getRootNode && e.getRootNode().host) || null;
    const newGroup = of => { groups.push({ of, heads: {}, cols: new Map(), n: 0 }); return groups.length - 1; };
    const sizeSaid = (el, name) => { const n = +(el.getAttribute(name) || 0); return Number.isInteger(n) && n > 0 ? n : 0; };
    // A cell's column: its place in the row, the ones that span several counted.
    const columnOf = cell => {
      const said = sizeSaid(cell, 'aria-colindex');
      if (said) return said - 1;
      let n = 0;
      for (let p = cell.previousElementSibling; p; p = p.previousElementSibling) if (isCell(p)) n += p.colSpan || 1;
      return n;
    };
    const stepOf = e => isCell(e) ? 'cell' + columnOf(e) : e.tagName + '.' + ((e.getAttribute('class') || '').trim().split(/\s+/)[0] || '');
    // An item's column in a row: the way down to it from the row, the same in each row of one shape.
    const columnIn = (row, el) => {
      const steps = [];
      for (let e = el, i = 0; e && e !== row.el && i < 40; e = above(e), i++) { steps.push(stepOf(e)); if (isCell(e)) break; }
      const way = steps.reverse().join('>'), cols = groups[row.g].cols;
      if (!cols.has(way)) cols.set(way, cols.size);
      return cols.get(way);
    };
    // A group as it's answered: how many rows the page says it has, and each column's heading by the columns under it.
    const saidGroup = g => {
      const heads = [...g.cols].flatMap(([way, col]) => { const h = g.heads[way.split('>')[0]]; return h ? [[col, h]] : []; });
      return { of: g.of || undefined, heads: heads.length ? heads : undefined };
    };
    const rowsIn = (node, kids, c) => {
      if (node.nodeType !== 1) return null;
      const table = node.closest && node.closest(TABLES);
      const list = [...kids].filter(k => k.nodeType === 1 && !SKIP.has(k.tagName) && !/^(BR|HR|WBR)$/.test(k.tagName));
      if (table && list.some(isRow)) {
        if (!tables.has(table)) tables.set(table, newGroup(sizeSaid(table, 'aria-rowcount')));
        const g = tables.get(table);
        return k => {
          if (!isRow(k)) return null;
          const cells = [...k.children].filter(isCell);
          const head = node.tagName === 'THEAD' || (cells.length > 1 && cells.every(x => x.tagName === 'TH' || x.getAttribute('role') === 'columnheader'));
          if (head) for (const x of cells) { const name = clip(textOf(x, 60), 60); if (name) groups[g].heads['cell' + columnOf(x)] = name; }
          return { g, r: head ? -1 : groups[g].n++, el: k };
        };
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
      apart = false;
      if (el && rows && rows.length) item.g = rows.map(row => [row.g, row.r, columnIn(row, el)]);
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
