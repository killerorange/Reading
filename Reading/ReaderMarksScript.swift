import Foundation

/// 选字、高亮绘制、点按命中。全部按几何矩形计算，不改书的 DOM。
enum ReaderMarksScript {
    static let source = #"""
(() => {
'use strict';
const XHTML = 'http://www.w3.org/1999/xhtml';
const core = () => window.__core;
let text = null, chars = null, sel = null, drawn = [], notes = null, fontPx = 0;

function reset() { text = null; chars = null; sel = null; drawn = []; notes = null; fontPx = 0; }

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
// 自定义标签 + all:initial，书里的 div/span 样式套不到标记上
function box(css) {
  const d = document.createElementNS(XHTML, 'reader-mark');
  d.style.cssText = 'all:initial;position:absolute;display:block;pointer-events:none;' + css;
  return d;
}

// 从 [s,e) 中去掉已经画过的部分
function uncovered(s, e, covered) {
  let parts = [[s, e]];
  for (const [a, b] of covered) {
    parts = parts.flatMap(([x, y]) => (b <= x || a >= y) ? [[x, y]] : [[x, a], [b, y]].filter(p => p[1] > p[0]));
  }
  return parts;
}

// 字体的选区框常比行距高，上下两行会压在一起：在重叠处从中间分开
function separateLines(rects) {
  rects.sort((a, b) => a.y - b.y);
  for (let i = 0; i < rects.length; i++) {
    const a = rects[i];
    for (let j = i + 1; j < rects.length && rects[j].y < a.y + a.h; j++) {
      const b = rects[j];
      const otherLine = b.y - a.y > Math.min(a.h, b.h) / 2;
      if (!otherLine || b.x >= a.x + a.w || a.x >= b.x + b.w) continue;
      const middle = (b.y + a.y + a.h) / 2;
      b.h = b.y + b.h - middle;
      b.y = middle;
      a.h = middle - a.y;
    }
  }
}

function draw(list, dark) {
  const old = document.getElementById('reader-marks');
  if (old) old.remove();
  drawn = [];
  if (!list || !list.length) return;
  const covered = [], pieces = [];
  // 新的在上：同一处文字只画最后一次选的样式
  for (let n = list.length - 1; n >= 0; n--) {
    const m = list[n], at = resolve(m.anchor);
    if (!at) continue;
    const rects = uncovered(at.s, at.e, covered).flatMap(([a, b]) => rectsFor(a, b));
    covered.push([at.s, at.e]);
    drawn.push({ id: m.id, s: at.s, e: at.e, rects });
    for (const r of rects) pieces.push({ ...r, rgb: m.rgb, underline: m.underline });
  }
  separateLines(pieces);

  const layer = box('left:0;top:0;width:0;height:0;');
  layer.id = 'reader-marks';
  // 同色的块放进一组，组内画实色，透明度只加在组上：无论怎么重叠，深浅都一样
  const groups = new Map();
  for (const r of pieces) {
    const key = (r.underline ? 'u' : 'h') + r.rgb;
    let group = groups.get(key);
    if (!group) {
      group = box('left:0;top:0;width:0;height:0;' +
        (r.underline ? '' : `opacity:${dark ? 0.32 : 0.38};` + (dark ? '' : 'mix-blend-mode:multiply;')));
      groups.set(key, group);
      layer.appendChild(group);
    }
    const look = r.underline ? `box-sizing:border-box;border-bottom:2px solid rgb(${r.rgb});`
                             : `background:rgb(${r.rgb});border-radius:2px;`;
    group.appendChild(box(`left:${r.x}px;top:${r.y}px;width:${r.w}px;height:${r.h}px;` + look));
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

// 选区用本章字符偏移表示，可以跨页。first/last 是首尾两个字，base 是拖动时固定不动的一端
function info() {
  if (!sel) return null;
  const W = core().W();
  const onPage = r => r && r.x + r.w / 2 >= window.scrollX && r.x + r.w / 2 < window.scrollX + W;
  return { rects: rectsFor(sel.s, sel.e).filter(onPage).map(client),
           text: allText().full.slice(sel.s, sel.e),
           hasStart: !!onPage(rectsFor(sel.first[0], sel.first[1])[0]),
           hasEnd: !!onPage(rectsFor(sel.last[0], sel.last[1])[0]) };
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
  const first = [list[a].s, list[a].e], last = [list[b].s, list[b].e];
  sel = { s: first[0], e: last[1], first, last, base: { first, last } };
  return info();
}

function extend(x, y) {
  const i = sel ? charAt(x, y, false) : -1;
  if (i >= 0) {
    const c = pageChars()[i], focus = [c.s, c.e];
    sel.first = c.s < sel.base.first[0] ? focus : sel.base.first;
    sel.last = c.e > sel.base.last[1] ? focus : sel.base.last;
    sel.s = sel.first[0];
    sel.e = sel.last[1];
  }
  return info();
}

// 抓住某个手柄：另一端固定
function grab(isStart) {
  if (sel) {
    const fixed = isStart ? sel.last : sel.first;
    sel.base = { first: fixed, last: fixed };
  }
  return info();
}

// 拖到屏幕边缘：翻页并继续扩选
function turn(delta, x, y) {
  const c = core(), p = c.page() + delta;
  if (!sel || p < 0 || p >= c.count()) return null;
  const moved = c.goto(p);
  chars = null;
  return { page: moved, selection: extend(x, y) };
}

// 与已有标记重叠时合并成一条，保证同一段文字只有一种样式
function anchor() {
  if (!sel) return null;
  let s = sel.s, e = sel.e;
  const merged = new Set();
  for (let grew = true; grew;) {
    grew = false;
    for (const m of drawn) {
      if (!merged.has(m.id) && m.s < e && m.e > s) {
        merged.add(m.id); s = Math.min(s, m.s); e = Math.max(e, m.e); grew = true;
      }
    }
  }
  return { ...anchorFor(s, e), merged: Array.from(merged) };
}

/* ---------- 脚注：排版后只算一次 ---------- */
const isNoteLink = a => a.classList.contains('duokan-footnote') || a.getAttribute('epub:type') === 'noteref';

function footnotes() {
  if (notes) return notes;
  const k = core().factor();
  notes = [];
  for (const a of document.body.querySelectorAll('a')) {
    if (!isNoteLink(a)) continue;
    const href = a.getAttribute('href') || '';
    const hash = href.indexOf('#');
    const target = hash >= 0 ? document.getElementById(decodeURIComponent(href.slice(hash + 1))) : null;
    if (!target) continue;   // 注释在别的文件里，按普通链接处理
    const boxes = [a, ...a.querySelectorAll('img, svg, sup')].flatMap(el => Array.from(el.getClientRects()))
      .filter(r => r.width > 0 && r.height > 0)
      .map(r => ({ x: r.left * k + window.scrollX, y: r.top * k + window.scrollY, w: r.width * k, h: r.height * k }));
    if (boxes.length) notes.push({ ...union(boxes), text: target.textContent.replace(/\s*\n\s*/g, '\n').trim() });
  }
  return notes;
}

// 随翻页结果返回给原生层，点按时不必再进 JS
function pageInfo(zoom) {
  if (!fontPx) {
    const p = Array.from(document.body.querySelectorAll('p'))
      .find(el => el.textContent.trim().length > 10 && !el.closest('.duokan-footnote-content'));
    fontPx = parseFloat(getComputedStyle(p || document.body).fontSize) * zoom;
  }
  const W = core().W();
  return { font: fontPx,
           notes: footnotes().filter(n => n.x >= window.scrollX - 1 && n.x < window.scrollX + W)
             .map(n => ({ ...client(n), text: n.text })) };
}

function tap(x, y) {
  const el = document.elementFromPoint(x, y);
  const a = el && el.closest('a');
  if (a && a.getAttribute('href')) return { kind: 'link', href: a.href };
  const X = x + window.scrollX, Y = y + window.scrollY;
  for (const m of drawn) {
    if (m.rects.some(r => X >= r.x - 2 && X <= r.x + r.w + 2 && Y >= r.y - 4 && Y <= r.y + r.h + 4)) {
      return { kind: 'mark', id: m.id, rect: client(union(m.rects)) };
    }
  }
  return { kind: 'none' };
}

window.__marks = { reset, draw, pageOf, start, extend, grab, turn, anchor, pageInfo, clear: () => { sel = null; }, tap };
})();
"""#
}
