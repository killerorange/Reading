import Foundation

/// 选字、高亮绘制、点按命中。全部按几何矩形计算，不改书的 DOM。
enum ReaderMarksScript {
    static let source = #"""
(() => {
'use strict';
const XHTML = 'http://www.w3.org/1999/xhtml';
const core = () => window.__core;
let text = null, chars = null, sel = null, drawn = [];

function reset() { text = null; chars = null; sel = null; drawn = []; }

function allText() {
  if (text) return text;
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const nodes = [], starts = [], map = new Map(), parts = [];
  let total = 0;
  while (walker.nextNode()) {
    const n = walker.currentNode;
    nodes.push(n); starts.push(total); map.set(n, total); parts.push(n.data);
    total += n.data.length;
  }
  return (text = { nodes, starts, map, full: parts.join(''), total });
}
const hidden = n => !n.data.trim() || n.parentElement.closest('.duokan-footnote-content, style, script');

function nodeIndex(offset) {
  const { nodes, starts } = allText();
  let lo = 0, hi = nodes.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (starts[mid] <= offset) lo = mid; else hi = mid - 1;
  }
  return lo;
}

/* ---------- 锚点 ---------- */
function pathOf(node) {
  const path = [];
  while (node && node !== document.body) {
    path.unshift(Array.prototype.indexOf.call(node.parentNode.childNodes, node));
    node = node.parentNode;
  }
  return path;
}
function nodeAt(path) {
  let node = document.body;
  for (const i of path) { node = node && node.childNodes[i]; }
  return node;
}
function anchorFor(s, e) {
  const t = allText();
  const i = nodeIndex(s), j = nodeIndex(e - 1);
  return { startPath: pathOf(t.nodes[i]), startOffset: s - t.starts[i],
           endPath: pathOf(t.nodes[j]), endOffset: e - t.starts[j],
           quote: t.full.slice(s, e), prefix: t.full.slice(Math.max(0, s - 24), s),
           suffix: t.full.slice(e, e + 24), textStart: s };
}
function resolve(a) {
  const t = allText();
  const n1 = nodeAt(a.startPath), n2 = nodeAt(a.endPath);
  if (t.map.has(n1) && t.map.has(n2)) {
    const s = t.map.get(n1) + a.startOffset, e = t.map.get(n2) + a.endOffset;
    if (t.full.slice(s, e) === a.quote) return { s, e };
  }
  // 降级：按摘录搜索，前后文最吻合、位置最近者
  if (!a.quote) return null;
  let best = null;
  for (let i = t.full.indexOf(a.quote); i >= 0; i = t.full.indexOf(a.quote, i + 1)) {
    let score = 0;
    const before = t.full.slice(Math.max(0, i - 24), i), after = t.full.slice(i + a.quote.length, i + a.quote.length + 24);
    while (score < before.length && score < a.prefix.length && before[before.length - 1 - score] === a.prefix[a.prefix.length - 1 - score]) score++;
    let tail = 0;
    while (tail < after.length && tail < a.suffix.length && after[tail] === a.suffix[tail]) tail++;
    score += tail;
    const distance = Math.abs(i - a.textStart);
    if (!best || score > best.score || (score === best.score && distance < best.distance)) best = { s: i, e: i + a.quote.length, score, distance };
  }
  return best;
}

/* ---------- 矩形（文档坐标） ---------- */
function rectsFor(s, e) {
  const t = allText(), k = core().factor(), range = document.createRange(), out = [];
  if (!t.nodes.length || e <= s) return out;
  for (let i = nodeIndex(s); i < t.nodes.length && t.starts[i] < e; i++) {
    const n = t.nodes[i];
    if (hidden(n)) continue;
    const a = Math.max(0, s - t.starts[i]), b = Math.min(n.data.length, e - t.starts[i]);
    if (b <= a) continue;
    range.setStart(n, a); range.setEnd(n, b);
    for (const r of range.getClientRects()) {
      if (r.width < 0.5) continue;
      const box = { x: r.left * k + window.scrollX, y: r.top * k + window.scrollY, w: r.width * k, h: r.height * k };
      const last = out[out.length - 1];
      if (last && Math.abs(last.y - box.y) < box.h / 2 && box.x >= last.x && box.x - (last.x + last.w) < box.h) {
        last.w = box.x + box.w - last.x;
      } else out.push(box);
    }
  }
  return out;
}
const client = r => ({ x: r.x - window.scrollX, y: r.y - window.scrollY, w: r.w, h: r.h });
function union(rects) {
  const x = Math.min(...rects.map(r => r.x)), y = Math.min(...rects.map(r => r.y));
  return { x, y, w: Math.max(...rects.map(r => r.x + r.w)) - x, h: Math.max(...rects.map(r => r.y + r.h)) - y };
}

/* ---------- 绘制 ---------- */
function draw(list, dark) {
  const old = document.getElementById('reader-marks');
  if (old) old.remove();
  drawn = [];
  if (!list || !list.length) return;
  const layer = document.createElementNS(XHTML, 'div');
  layer.id = 'reader-marks';
  layer.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;margin:0;padding:0;';
  for (const m of list) {
    const at = resolve(m.anchor);
    if (!at) continue;
    const rects = rectsFor(at.s, at.e);
    drawn.push({ id: m.id, rects });
    for (const r of rects) {
      const d = document.createElementNS(XHTML, 'div');
      d.style.cssText = `position:absolute;left:${r.x}px;top:${r.y}px;width:${r.w}px;height:${r.h}px;pointer-events:none;margin:0;padding:0;`;
      if (m.underline) {
        d.style.boxSizing = 'border-box';
        d.style.borderBottom = `2px solid rgb(${m.rgb})`;
      } else {
        d.style.background = `rgba(${m.rgb},${dark ? 0.32 : 0.38})`;
        d.style.borderRadius = '2px';
        if (!dark) d.style.mixBlendMode = 'multiply';
      }
      layer.appendChild(d);
    }
  }
  document.documentElement.appendChild(layer);
}

function pageOf(anchor) {
  const at = resolve(anchor);
  if (!at) return 0;
  const r = rectsFor(at.s, at.s + 1)[0];
  return r ? Math.floor((r.x + 1) / core().W()) : 0;
}

/* ---------- 选字（仅当前页） ---------- */
function pageChars() {
  if (chars && chars.page === core().page()) return chars.list;
  const t = allText(), c = core(), p = c.page(), k = c.factor(), W = c.W();
  const from = c.offsetOfPage(p), to = c.offsetOfPage(p + 1);
  const range = document.createRange(), list = [];
  for (let i = t.nodes.length ? nodeIndex(from) : 0; i < t.nodes.length && t.starts[i] < to; i++) {
    const n = t.nodes[i];
    if (hidden(n)) continue;
    let at = Math.max(0, from - t.starts[i]);
    while (at < n.data.length && t.starts[i] + at < to) {
      const size = n.data.codePointAt(at) > 0xFFFF ? 2 : 1;
      range.setStart(n, at); range.setEnd(n, at + size);
      const r = range.getClientRects()[0];
      if (r && r.width > 0.5) {
        const x = r.left * k;
        if (x >= 0 && x < W) list.push({ s: t.starts[i] + at, e: t.starts[i] + at + size, node: i, x, y: r.top * k, w: r.width * k, h: r.height * k });
      }
      at += size;
    }
  }
  chars = { page: p, list };
  return list;
}

function charAt(x, y, strict) {
  const list = pageChars();
  let best = -1, score = Infinity;
  for (let i = 0; i < list.length; i++) {
    const c = list[i];
    const dx = Math.max(c.x - x, 0, x - c.x - c.w), dy = Math.max(c.y - y, 0, y - c.y - c.h);
    if (strict && (dx > 16 || dy > 10)) continue;
    const s = dy * 1000 + dx;
    if (s < score) { score = s; best = i; }
  }
  return best;
}

function info() {
  if (!sel) return null;
  const list = pageChars(), s = list[sel.a].s, e = list[sel.b].e;
  return { rects: rectsFor(s, e).map(client), text: allText().full.slice(s, e) };
}

function start(x, y) {
  const i = charAt(x, y, true);
  if (i < 0) return null;
  const list = pageChars(), t = allText(), node = list[i].node;
  let a = i, b = i;
  if (window.Intl && Intl.Segmenter) {   // 长按先选中一个词
    const local = list[i].s - t.starts[node];
    for (const part of new Intl.Segmenter('zh', { granularity: 'word' }).segment(t.nodes[node].data)) {
      if (local >= part.index && local < part.index + part.segment.length) {
        const s = t.starts[node] + part.index, e = s + part.segment.length;
        while (a > 0 && list[a - 1].s >= s) a--;
        while (b < list.length - 1 && list[b + 1].e <= e) b++;
        break;
      }
    }
  }
  sel = { a, b, base: [a, b] };
  return info();
}
function extend(x, y) {
  const i = sel ? charAt(x, y, false) : -1;
  if (i >= 0) { sel.a = Math.min(sel.base[0], i); sel.b = Math.max(sel.base[1], i); }
  return info();
}
function handle(isStart, x, y) {
  const i = sel ? charAt(x, y, false) : -1;
  if (i >= 0) { if (isStart) sel.a = Math.min(i, sel.b); else sel.b = Math.max(i, sel.a); }
  return info();
}
function anchor() {
  if (!sel) return null;
  const list = pageChars();
  return anchorFor(list[sel.a].s, list[sel.b].e);
}

/* ---------- 点按命中 ---------- */
function footnoteAt(x, y) {
  const k = core().factor();
  let best = null;
  for (const a of document.body.querySelectorAll('a')) {
    if (!(a.classList.contains('duokan-footnote') || a.getAttribute('epub:type') === 'noteref')) continue;
    const boxes = [a, ...a.querySelectorAll('img, svg, sup')].flatMap(el => Array.from(el.getClientRects()))
      .filter(r => r.width > 0 && r.height > 0)
      .map(r => ({ x: r.left * k, y: r.top * k, w: r.width * k, h: r.height * k }));
    if (!boxes.length) continue;
    const u = union(boxes), cx = u.x + u.w / 2, cy = u.y + u.h / 2;
    // 热区至少 44×44，图标外观不变
    if (Math.abs(x - cx) > Math.max(22, u.w / 2) || Math.abs(y - cy) > Math.max(22, u.h / 2)) continue;
    const d = Math.hypot(x - cx, y - cy);
    if (!best || d < best.d) best = { d, a, rect: u };
  }
  return best;
}

function tap(x, y) {
  const note = footnoteAt(x, y);
  if (note) {
    const href = note.a.getAttribute('href') || '';
    const hash = href.indexOf('#');
    const target = hash >= 0 ? document.getElementById(decodeURIComponent(href.slice(hash + 1))) : null;
    if (target) return { kind: 'note', text: target.textContent.trim(), rect: note.rect };
    return { kind: 'link', href: note.a.href };
  }
  const el = document.elementFromPoint(x, y);
  const a = el && el.closest('a');
  if (a && a.getAttribute('href')) return { kind: 'link', href: a.href };
  const X = x + window.scrollX, Y = y + window.scrollY;
  for (let i = drawn.length - 1; i >= 0; i--) {
    const m = drawn[i];
    if (m.rects.some(r => X >= r.x - 2 && X <= r.x + r.w + 2 && Y >= r.y - 4 && Y <= r.y + r.h + 4)) {
      return { kind: 'mark', id: m.id, rect: client(union(m.rects)) };
    }
  }
  return { kind: 'none' };
}

window.__marks = { reset, draw, pageOf, start, extend, handle, anchor, clear: () => { sel = null; }, tap };
})();
"""#
}
