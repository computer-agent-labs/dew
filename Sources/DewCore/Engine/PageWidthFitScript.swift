import Foundation

/// The page-width fit's measuring script, as a Chromium page's renderer runs it (the helper's `kPageWidthFit`; `make lint`
/// checks the two are the same, rule 22). It evaluates to a factory: given `report(query, status, client, content, scale,
/// responsive, observing, cssWidth)`, it returns the action `(query, expectedScale, width, height, actualWidth, fitted,
/// previousWidth)`, `query` 0 stopping it. Status 0 is no reading, 1 a root that can't scroll sideways, 2 measured; a
/// report with query 0 and `observing` says the layout changed. A WebKit page runs it in Dew's own world.
public enum PageWidthFitScript {
  public static let script = #"""

  (report => {
    'use strict';
    // Shift accessible media-query thresholds to compare the previous fit, current fit and
    // Actual Size. Opaque stylesheets, container queries and script-only layouts provide no
    // breakpoint signal here.
    const widthQueryChanges = (previous, viewport, actual) => {
      const offsets = [viewport - previous, viewport - actual].filter(offset => offset !== 0);
      if (!offsets.length) return false;
      const length = /[-+]?(?:\d*\.)?\d+(?:[a-z]+)?/.source;
      const operator = /\s*(?::|<=?|>=?|=)\s*/.source;
      const feature = new RegExp('\\(\\s*(?:(?:min-|max-)?width' + operator + length +
        '|' + length + operator + 'width(?:' + operator + length + ')?)\\s*\\)', 'gi');
      const value = new RegExp(length, 'gi');
      const checked = new Set();
      const changes = text => {
        if (!text || checked.has(text)) return false;
        checked.add(text);
        return offsets.some(offset => {
          const moved = text.replace(feature, part => part.replace(value, size =>
            'calc(' + (Number(size) === 0 ? '0px' : size) + ' + ' + offset + 'px)'));
          return moved !== text && matchMedia(text).matches !== matchMedia(moved).matches;
        });
      };
      const rulesChange = rules => Array.from(rules).some(rule =>
        (rule instanceof CSSMediaRule && changes(rule.media.mediaText)) ||
        (rule instanceof CSSImportRule && sheetChanges(rule.styleSheet)) ||
        (rule.cssRules && rulesChange(rule.cssRules)));
      const sheetChanges = sheet => {
        if (!sheet || sheet.disabled) return false;
        if (sheet.media.mediaText && !matchMedia(sheet.media.mediaText).matches) return changes(sheet.media.mediaText);
        if (changes(sheet.media.mediaText)) return true;
        try { return rulesChange(sheet.cssRules); }
        catch (error) {
          if (error.name !== 'SecurityError') throw error;
          return false;
        }
      };
      return Array.from(document.styleSheets).some(sheetChanges) || document.adoptedStyleSheets.some(sheetChanges);
    };
    const doc = document;
    let sizes, changes, idle, frame, quiet, tall, lastChange, lastReading, samplePending;
    let lastTallCheck = -Infinity;
    let observedChildren = [];
    const sameViewport = reading => innerWidth === reading.width && innerHeight === reading.height &&
      devicePixelRatio === reading.scale;
    const geometry = () => {
      if (doc !== document || doc.hidden || doc.readyState !== 'complete' || doc.fullscreenElement ||
          !['text/html', 'application/xhtml+xml'].includes(doc.contentType) || visualViewport?.scale !== 1) return null;
      return {width: innerWidth, height: innerHeight, scale: devicePixelRatio};
    };
    const read = (viewport, fitted) => {
      const root = doc.scrollingElement;
      if (!root || root.clientWidth < 1) return null;
      const client = root.clientWidth, content = root.scrollWidth;
      let locked = false;
      if (content > client || fitted) {
        const html = getComputedStyle(doc.documentElement).overflowX;
        const overflow = html === 'visible' && doc.body ? getComputedStyle(doc.body).overflowX : html;
        locked = overflow === 'hidden' || overflow === 'clip';
      }
      return {...viewport, client, content, locked};
    };
    const cancel = () => {
      if (idle !== undefined) cancelIdleCallback(idle);
      if (frame !== undefined) cancelAnimationFrame(frame);
      clearTimeout(quiet);
      clearTimeout(tall);
      idle = frame = quiet = tall = undefined;
      samplePending = false;
    };
    const stop = () => {
      cancel();
      sizes?.disconnect();
      changes?.disconnect();
      sizes = changes = undefined;
      observedChildren = [];
      lastReading = undefined;
      window.removeEventListener('pagehide', pageHidden);
    };
    const pageHidden = () => {
      stop();
      report(0, 0, 0, 0, 0, false, false, 0);
    };
    const recheck = () => {
      quiet = undefined;
      if (!lastReading || samplePending || !sameViewport(lastReading)) return;
      const remaining = 120 - (performance.now() - lastChange);
      if (remaining > 0) {
        quiet = setTimeout(recheck, remaining);
        return;
      }
      if (idle !== undefined) return;
      idle = requestIdleCallback(() => {
        idle = undefined;
        if (!lastReading || !sameViewport(lastReading) || !geometry()) return;
        const reading = read(lastReading, true);
        if (reading && (reading.content - reading.client !== lastReading.content - lastReading.client ||
            reading.locked !== lastReading.locked)) {
          lastReading = reading;
          report(0, 0, 0, 0, 0, false, true, 0);
        }
      }, {timeout: 300});
    };
    const layoutChanged = () => {
      // Pane motion and our own zoom changes are already handled by the browser.
      if (!lastReading || samplePending || !sameViewport(lastReading)) return;
      lastChange = performance.now();
      if (quiet === undefined) quiet = setTimeout(recheck, 120);
    };
    // A box that only grows taller (a feed) can still carry a deeper child that grows wider, such as
    // an auto-width image. Throttle that check to at most one every 2 s, never per frame; a growth while
    // the timer waits is covered by it.
    const grewTaller = () => {
      if (tall !== undefined) return;
      tall = setTimeout(() => {
        tall = undefined;
        lastTallCheck = performance.now();
        layoutChanged();
      }, Math.max(0, 2000 - (performance.now() - lastTallCheck)));
    };
    const observeChildren = () => {
      const next = [];
      // An out-of-flow ad can change scrollWidth without changing either root box. Watch a bounded
      // set of body children on already overflowing pages, without traversing the feed.
      for (let child = doc.body?.firstElementChild; child && next.length < 16; child = child.nextElementSibling) {
        next.push(child);
        if (!observedChildren.includes(child)) sizes.observe(child, {box: 'border-box'});
      }
      for (const child of observedChildren) if (!next.includes(child)) sizes.unobserve(child);
      observedChildren = next;
    };
    const observe = () => {
      if (sizes) return;
      const boxes = new WeakMap();
      sizes = new ResizeObserver(entries => {
        let widthChanged = false, heightChanged = false;
        for (const {target, borderBoxSize, contentRect} of entries) {
          // Physical sizes of both boxes: padding or a border can move either one alone (a padded child
          // widens its border box; a padded fixed-width body narrows its content box). A logical inline size
          // is the height in vertical writing modes; the mode is read once, when the box is first seen.
          const seen = boxes.get(target);
          const vertical = seen ? seen.vertical : !getComputedStyle(target).writingMode.startsWith('horizontal');
          const border = borderBoxSize?.[0];
          const box = {vertical, width: contentRect.width, height: contentRect.height,
                       borderWidth: border ? (vertical ? border.blockSize : border.inlineSize) : contentRect.width,
                       borderHeight: border ? (vertical ? border.inlineSize : border.blockSize) : contentRect.height};
          if (seen && (seen.width !== box.width || seen.borderWidth !== box.borderWidth)) widthChanged = true;
          else if (seen && (seen.height !== box.height || seen.borderHeight !== box.borderHeight)) heightChanged = true;
          boxes.set(target, box);
        }
        if (widthChanged) layoutChanged();
        else if (heightChanged) grewTaller();
      });
      sizes.observe(doc.documentElement);
      if (doc.body) sizes.observe(doc.body);
      observeChildren();
      // Track scroll-lock changes on the root and direct body inserts only. No subtree observer.
      changes = new MutationObserver(records => {
        if (records.some(record => record.type === 'childList')) observeChildren();
        layoutChanged();
      });
      const attributes = {attributes: true, attributeFilter: ['class', 'style', 'hidden']};
      changes.observe(doc.documentElement, attributes);
      if (doc.body) changes.observe(doc.body, {...attributes, childList: true});
    };

    return (query, expectedScale, width, height, actualWidth, fitted, previousWidth) => {
      if (!query) { stop(); return; }
      cancel();
      window.addEventListener('pagehide', pageHidden, {once: true});
      samplePending = true;
      const expires = performance.now() + 300;
      const schedule = () => { idle = requestIdleCallback(sample, {timeout: 300}); };
      const sample = () => {
        idle = undefined;
        const viewport = geometry();
        if (viewport && (Math.abs(viewport.width - width) > 2 || Math.abs(viewport.height - height) > 2 ||
            (expectedScale && Math.abs(viewport.scale - expectedScale) > 0.003)) && performance.now() < expires) {
          frame = requestAnimationFrame(() => { frame = undefined; schedule(); });
          return;
        }
        samplePending = false;
        const matched = viewport && Math.abs(viewport.width - width) <= 2 && Math.abs(viewport.height - height) <= 2 &&
          (!expectedScale || Math.abs(viewport.scale - expectedScale) <= 0.003);
        const reading = matched ? read(viewport, fitted) : null;
        if (!reading) {
          if (!sizes) stop();
          report(query, 0, 0, 0, 0, false, Boolean(sizes), 0);
          return;
        }
        const keep = fitted || reading.content > reading.client;
        if (keep) {
          lastReading = reading;
          observe();
        } else {
          stop();
        }
        let responsive = false;
        if (!reading.locked && actualWidth > 0 && previousWidth > 0) {
          try { responsive = widthQueryChanges(previousWidth, reading.width, actualWidth); }
          catch (_) { /* An unreadable query does not invalidate the width sample. */ }
        }
        report(query, reading.locked ? 1 : 2, reading.client, reading.content, reading.scale, responsive, keep, reading.width);
      };
      schedule();
    };
  })

  """#
}
