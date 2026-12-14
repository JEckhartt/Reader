enum ReaderJS {
    // Injected into every chapter. Handles pagination (CSS columns + translate),
    // position tracking via text offsets, highlights, search and footnotes.
    static let source = #"""
(function () {
  if (window.__reader) { return; }
  var R = {};
  window.__reader = R;
  var d = document;
  function post(m) { try { window.webkit.messageHandlers.reader.postMessage(m); } catch (e) {} }

  var head = d.head || d.getElementsByTagName('head')[0];
  if (!head) { head = d.createElement('head'); d.documentElement.insertBefore(head, d.documentElement.firstChild); }
  // The early script (below) already put these in before the first paint; reuse them.
  if (!d.getElementById('__readerVP')) {
    var vp = d.createElement('meta');
    vp.id = '__readerVP';
    vp.setAttribute('name', 'viewport');
    vp.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
    head.appendChild(vp);
  }
  var userStyle = d.getElementById('__readerUser') || d.createElement('style');
  var pageStyle = d.getElementById('__readerPage') || d.createElement('style');
  head.appendChild(userStyle);
  head.appendChild(pageStyle);

  // Body text the book aligns left or justified follows the Justify setting (data-ra);
  // text the book centres or right-aligns (titles, dedications) keeps its alignment.
  if (d.body) {
    var blocks = d.body.querySelectorAll('p, li, dd, dt, blockquote, div');
    for (var i = 0; i < blocks.length; i++) {
      var ta = getComputedStyle(blocks[i]).textAlign;
      if (ta === 'left' || ta === 'start' || ta === 'justify' || ta === 'auto' || ta === '-webkit-auto') { blocks[i].setAttribute('data-ra', ''); }
    }
  }

  var cfg = { paginated: true, margin: 24, top: 36, bottom: 36, animate: true };
  var page = 0, pages = 1, textCache = null, posTimer = null, lastStart = -1, applied = false;
  var lastW = 0, lastH = 0;

  function body() { return d.body; }
  function W() { return window.innerWidth; }
  function H() { return window.innerHeight; }
  function clampPage(p) { return Math.max(0, Math.min(pages - 1, p)); }
  function se() { return d.scrollingElement || d.documentElement; }

\#(pageCSSFunction)
  function reset() { var b = body(); b.style.transition = 'none'; b.style.transform = 'none'; void b.offsetWidth; }

  function show(animated) {
    if (!cfg.paginated) { return; }
    var b = body();
    b.style.transition = (animated && cfg.animate) ? 'transform 0.3s cubic-bezier(0.22, 0.61, 0.36, 1)' : 'none';
    b.style.transform = 'translate3d(' + (-page * W()) + 'px,0,0)';
  }

  function countPages() {
    if (!cfg.paginated) { return 1; }
    var b = body();
    var sw = Math.max(b.scrollWidth, d.documentElement.scrollWidth);
    return Math.max(1, Math.ceil((sw - cfg.margin - 1) / W()));
  }

  function textNodes() {
    var out = [], w = d.createTreeWalker(body(), NodeFilter.SHOW_TEXT, null), n;
    while ((n = w.nextNode())) { out.push(n); }
    return out;
  }
  function fullText() {
    if (textCache === null) {
      var s = '', ns = textNodes();
      for (var i = 0; i < ns.length; i++) { s += ns[i].data; }
      textCache = s;
    }
    return textCache;
  }
  function offsetAt(node, off) {
    try { var r = d.createRange(); r.setStart(body(), 0); r.setEnd(node, off); return r.toString().length; } catch (e) { return -1; }
  }
  function locate(target, isEnd) {
    var ns = textNodes(), acc = 0;
    for (var i = 0; i < ns.length; i++) {
      var len = ns[i].data.length;
      if (isEnd ? target <= acc + len : target < acc + len) { return [ns[i], Math.max(0, target - acc)]; }
      acc += len;
    }
    if (ns.length) { var last = ns[ns.length - 1]; return [last, last.data.length]; }
    return null;
  }
  function rangeFor(s, e) {
    var a = locate(s, false), b = locate(Math.max(s, e), true);
    if (!a || !b) { return null; }
    try { var r = d.createRange(); r.setStart(a[0], a[1]); r.setEnd(b[0], b[1]); return r; } catch (err) { return null; }
  }
  function rectForOffset(off) {
    var r = rangeFor(off, off + 1);
    if (!r) { return null; }
    var rs = r.getClientRects();
    for (var i = 0; i < rs.length; i++) { if (rs[i].width > 0 || rs[i].height > 0) { return rs[i]; } }
    return r.getBoundingClientRect();
  }
  function pageOfX(x) { return clampPage(Math.floor((x + cfg.margin * 0.5 + 1) / W())); }

  function caretOffset(x, y) {
    var r = d.caretRangeFromPoint ? d.caretRangeFromPoint(x, y) : null;
    if (r && r.startContainer && r.startContainer.nodeType === 3 && body().contains(r.startContainer)) {
      return offsetAt(r.startContainer, r.startOffset);
    }
    return -1;
  }
  function firstVisibleOffset() {
    var w = W(), h = H(), m = cfg.margin;
    for (var y = cfg.top + 6; y < h - cfg.bottom; y += 18) {
      for (var x = m + 4; x < w - m; x += 48) { var o = caretOffset(x, y); if (o >= 0) { return o; } }
    }
    return -1;
  }
  function lastVisibleOffset() {
    var w = W(), h = H(), m = cfg.margin;
    for (var y = h - cfg.bottom - 6; y > cfg.top; y -= 18) {
      for (var x = w - m - 4; x > m; x -= 48) { var o = caretOffset(x, y); if (o >= 0) { return o; } }
    }
    return -1;
  }

  function findRange(q, n) {
    var t = fullText().toLowerCase(), ql = q.toLowerCase(), idx = -1, from = 0;
    for (var i = 0; i <= n; i++) {
      var k = t.indexOf(ql, from);
      if (k < 0) { break; }
      idx = k; from = k + 1;
    }
    if (idx < 0) { return null; }
    return [idx, idx + q.length];
  }

  // Returns a page index (paginated) or a scroll Y. Requires reset() in paginated mode.
  function resolve(target) {
    if (!target) { return 0; }
    if (target.end) { return cfg.paginated ? pages - 1 : 1e9; }
    var rect = null;
    if (typeof target.offset === 'number' && target.offset >= 0) {
      rect = rectForOffset(target.offset);
    } else if (target.anchor) {
      var el = d.getElementById(target.anchor) || d.getElementsByName(target.anchor)[0];
      if (el) { rect = el.getBoundingClientRect(); }
    } else if (target.search) {
      var rg = findRange(target.search.q, target.search.n || 0);
      if (rg) { flash(rg[0], rg[1]); rect = rectForOffset(rg[0]); }
    } else if (typeof target.fraction === 'number') {
      if (cfg.paginated) { return Math.round(target.fraction * (pages - 1)); }
      return target.fraction * Math.max(0, se().scrollHeight - H());
    }
    if (!rect) { return 0; }
    return cfg.paginated ? pageOfX(rect.left) : Math.max(0, rect.top + window.scrollY - cfg.top);
  }

  function layout(target) {
    var b = body();
    if (!b) { post({ type: 'ready', page: 0, pages: 1 }); return; }
    pageStyle.textContent = pageCSS();
    textCache = null;
    lastW = W(); lastH = H();
    if (cfg.paginated) {
      reset();
      pages = countPages();
      page = clampPage(resolve(target));
      show(false);
    } else {
      pages = 1; page = 0;
      window.scrollTo(0, resolve(target));
    }
    applied = true;
    // Report ready only after the styled page has been painted (two frames later),
    // so the app never reveals the book's unstyled first paint.
    requestAnimationFrame(function () { requestAnimationFrame(function () {
      post({ type: 'ready', page: page, pages: pages });
    }); });
    schedulePos();
  }

  R.apply = function (css, c, target) {
    var keep = null;
    if (!target) {
      var o = applied ? firstVisibleOffset() : -1;
      keep = o >= 0 ? { offset: o } : (lastStart >= 0 ? { offset: lastStart } : { fraction: 0 });
    }
    cfg = c;
    userStyle.textContent = css;
    layout(target || keep);
  };

  R.go = function (target) {
    if (cfg.paginated) { reset(); page = clampPage(resolve(target)); show(false); }
    else { window.scrollTo(0, resolve(target)); }
    post({ type: 'page', page: page, pages: pages });
    schedulePos();
  };

  R.next = function () {
    if (cfg.paginated) {
      if (page < pages - 1) { page++; show(true); post({ type: 'page', page: page, pages: pages }); schedulePos(); }
      else { post({ type: 'edge', dir: 1 }); }
    } else {
      var max = se().scrollHeight - H();
      if (window.scrollY >= max - 4) { post({ type: 'edge', dir: 1 }); }
      else { window.scrollBy({ top: H() - cfg.top - 48, behavior: 'smooth' }); }
    }
  };
  R.prev = function () {
    if (cfg.paginated) {
      if (page > 0) { page--; show(true); post({ type: 'page', page: page, pages: pages }); schedulePos(); }
      else { post({ type: 'edge', dir: -1 }); }
    } else {
      if (window.scrollY <= 4) { post({ type: 'edge', dir: -1 }); }
      else { window.scrollBy({ top: -(H() - cfg.top - 48), behavior: 'smooth' }); }
    }
  };

  function schedulePos() {
    clearTimeout(posTimer);
    posTimer = setTimeout(reportPos, cfg.paginated && cfg.animate ? 340 : 60);
  }
  function reportPos() {
    if (!body()) { return; }
    var s = firstVisibleOffset(), e = lastVisibleOffset(), frac;
    if (cfg.paginated) { frac = pages > 1 ? page / (pages - 1) : 0; }
    else { var max = Math.max(1, se().scrollHeight - H()); frac = Math.min(1, Math.max(0, window.scrollY / max)); }
    if (s >= 0) { lastStart = s; }
    var snip = s >= 0 ? fullText().substr(s, 160).replace(/\s+/g, ' ').trim() : '';
    post({ type: 'pos', page: page, pages: pages, start: s, end: e, fraction: frac, snippet: snip });
  }

  var scrollT = null;
  window.addEventListener('scroll', function () {
    if (cfg.paginated) { return; }
    clearTimeout(scrollT);
    scrollT = setTimeout(reportPos, 250);
  }, { passive: true });

  var resizeT = null;
  window.addEventListener('resize', function () {
    if (!applied) { return; }
    clearTimeout(resizeT);
    resizeT = setTimeout(function () {
      if (W() === lastW && H() === lastH) { return; }
      layout(lastStart >= 0 ? { offset: lastStart } : { fraction: 0 });
    }, 150);
  });

  // Highlights
  function wrap(s, e, id, cls) {
    var ns = textNodes(), acc = 0;
    for (var i = 0; i < ns.length; i++) {
      var n = ns[i], len = n.data.length;
      var a = Math.max(s, acc), b = Math.min(e, acc + len);
      if (a < b) {
        var p = n.parentNode, pn = p ? p.nodeName.toLowerCase() : '';
        var inSvg = p && p.namespaceURI && p.namespaceURI.indexOf('svg') >= 0;
        if (p && pn !== 'script' && pn !== 'style' && !inSvg && n.data.substring(a - acc, b - acc).trim() !== '') {
          var node = n;
          if (b - acc < len) { node.splitText(b - acc); }
          if (a - acc > 0) { node = node.splitText(a - acc); }
          var mk = d.createElement('mark');
          mk.className = cls;
          mk.setAttribute('data-id', id);
          node.parentNode.insertBefore(mk, node);
          mk.appendChild(node);
        }
      }
      acc += len;
    }
  }
  function unwrap(id) {
    var ms = d.querySelectorAll('mark[data-id="' + id + '"]');
    for (var i = 0; i < ms.length; i++) {
      var m = ms[i], p = m.parentNode;
      while (m.firstChild) { p.insertBefore(m.firstChild, m); }
      p.removeChild(m);
      p.normalize();
    }
  }
  var flashT = null;
  function flash(s, e) {
    unwrap('flash');
    wrap(s, e, 'flash', 'hl-flash');
    clearTimeout(flashT);
    flashT = setTimeout(function () { unwrap('flash'); }, 2500);
  }
  R.setHighlights = function (list) {
    for (var i = 0; i < list.length; i++) { var h = list[i]; wrap(h.s, h.e, h.id, 'hl hl-' + h.c); }
  };
  R.addHighlight = function (id, s, e, c) { wrap(s, e, id, 'hl hl-' + c); };
  R.removeHighlight = function (id) { unwrap(id); };
  R.updateHighlight = function (id, c) {
    var ms = d.querySelectorAll('mark[data-id="' + id + '"]');
    for (var i = 0; i < ms.length; i++) { ms[i].className = 'hl hl-' + c; }
  };
  R.clearSelection = function () { var s = window.getSelection(); if (s) { s.removeAllRanges(); } };

  var selT = null;
  d.addEventListener('selectionchange', function () {
    clearTimeout(selT);
    selT = setTimeout(function () {
      var s = window.getSelection();
      if (!s || s.isCollapsed || s.rangeCount === 0) { post({ type: 'selection', text: '' }); return; }
      var r = s.getRangeAt(0), text = s.toString();
      if (!text.trim()) { post({ type: 'selection', text: '' }); return; }
      post({ type: 'selection', text: text, start: offsetAt(r.startContainer, r.startOffset), end: offsetAt(r.endContainer, r.endOffset) });
    }, 200);
  });

  R.hit = function (x, y) {
    var s = window.getSelection();
    if (s && !s.isCollapsed && s.toString().trim()) { return 'sel'; }
    var el = d.elementFromPoint(x, y);
    while (el && el.nodeType === 1) {
      var tag = el.nodeName.toLowerCase();
      if (tag === 'a' && el.getAttribute('href')) { return 'link'; }
      if (tag === 'mark' && el.getAttribute('data-id') && el.getAttribute('data-id') !== 'flash') { return 'hl:' + el.getAttribute('data-id'); }
      el = el.parentNode;
    }
    return 'none';
  };

  // Footnote pop-ups for same-document note references.
  function isNoteRef(a) {
    var t = ((a.getAttribute('epub:type') || '') + ' ' + (a.getAttribute('role') || '')).toLowerCase();
    if (t.indexOf('noteref') >= 0) { return true; }
    var txt = (a.textContent || '').trim();
    return txt.length > 0 && txt.length <= 5 && /^[\[\(]?[0-9*†‡§]{1,3}[\]\)]?$/.test(txt);
  }
  function noteText(a) {
    var href = a.getAttribute('href') || '', hash = href.indexOf('#');
    if (hash < 0) { return null; }
    var file = href.substring(0, hash), id = decodeURIComponent(href.substring(hash + 1));
    if (file) {
      var here = decodeURIComponent(location.pathname.split('/').pop());
      if (decodeURIComponent(file.split('/').pop()) !== here) { return null; }
    }
    var el = d.getElementById(id);
    if (!el) { return null; }
    var box = el, tag = el.nodeName.toLowerCase();
    if (tag === 'a' || tag === 'span' || tag === 'sup') {
      box = el.parentNode;
      while (box && box !== body() && !/^(p|li|aside|div|section|dd|blockquote)$/i.test(box.nodeName)) { box = box.parentNode; }
      if (!box || box === body()) { box = el; }
    }
    var text = (box.textContent || '').replace(/\s+/g, ' ').trim();
    return text ? text.substring(0, 2000) : null;
  }
  d.addEventListener('click', function (e) {
    var el = e.target;
    while (el && el.nodeType === 1 && el.nodeName.toLowerCase() !== 'a') { el = el.parentNode; }
    if (!el || el.nodeType !== 1 || !isNoteRef(el)) { return; }
    var t = noteText(el);
    if (t) { e.preventDefault(); e.stopPropagation(); post({ type: 'note', text: t }); }
  }, true);
})();
"""#

    /// Shared by both scripts; reads `cfg` from the enclosing function.
    static let pageCSSFunction = #"""
  function pageCSS() {
    var w = W(), h = H(), m = cfg.margin;
    if (cfg.paginated) {
      return 'html{overflow:hidden !important;height:' + h + 'px !important;width:' + w + 'px !important;margin:0 !important;padding:0 !important;}' +
        'body{margin:0 !important;box-sizing:border-box !important;width:' + w + 'px !important;max-width:none !important;min-width:0 !important;' +
        'height:' + h + 'px !important;min-height:0 !important;max-height:none !important;' +
        'padding:' + cfg.top + 'px ' + m + 'px ' + cfg.bottom + 'px ' + m + 'px !important;' +
        '-webkit-column-width:' + (w - 2 * m) + 'px !important;column-width:' + (w - 2 * m) + 'px !important;' +
        '-webkit-column-gap:' + (2 * m) + 'px !important;column-gap:' + (2 * m) + 'px !important;column-fill:auto !important;' +
        'overflow:visible !important;position:relative !important;}' +
        'img,svg,video,figure{max-height:' + (h - cfg.top - cfg.bottom - 4) + 'px !important;max-width:100% !important;object-fit:contain;' +
        '-webkit-column-break-inside:avoid;break-inside:avoid;}';
    }
    return 'html{overflow-x:hidden !important;margin:0 !important;padding:0 !important;height:auto !important;}' +
      'body{margin:0 !important;box-sizing:border-box !important;max-width:none !important;width:auto !important;height:auto !important;' +
      'padding:' + cfg.top + 'px ' + m + 'px ' + (cfg.bottom + 40) + 'px ' + m + 'px !important;transform:none !important;}' +
      'img,svg,video{max-width:100% !important;height:auto;}';
  }
"""#

    /// Runs before the chapter is parsed: puts the viewport and Reader's styles in place
    /// (kept last in <head>, so they win over the book's own CSS) before anything is drawn.
    static func early(css: String, cfg: String) -> String {
        #"""
(function () {
  var d = document, cfg = \#(cfg);
  function W() { return window.innerWidth; }
  function H() { return window.innerHeight; }
  \#(pageCSSFunction)
  var vp = d.createElement('meta');
  vp.id = '__readerVP';
  vp.setAttribute('name', 'viewport');
  vp.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
  var u = d.createElement('style'); u.id = '__readerUser'; u.textContent = \#(css);
  var p = d.createElement('style'); p.id = '__readerPage';
  function place() {
    var t = d.head || d.documentElement;
    if (!t) { return; }
    if (vp.parentNode !== t) { t.insertBefore(vp, t.firstChild); }
    if (t.lastChild !== p || p.previousSibling !== u) { t.appendChild(u); t.appendChild(p); }
    var c = pageCSS();
    if (p.textContent !== c) { p.textContent = c; }
  }
  place();
  var mo = new MutationObserver(place);
  mo.observe(d, { childList: true, subtree: true });
  d.addEventListener('DOMContentLoaded', function () { mo.disconnect(); place(); });
})();
"""#
    }
}
