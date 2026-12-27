import Foundation

/// 注入页面的排版脚本。运行在独立 ContentWorld，书内脚本被禁用。
enum ReaderScript {
    static let source = #"""
(() => {
'use strict';
const XHTML = 'http://www.w3.org/1999/xhtml';
const make = (tag, id) => { const e = document.createElementNS(XHTML, tag); e.id = id; return e; };

/* ---------- viewport（documentStart 执行） ---------- */
const VIEWPORT = 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';
function fixViewport() {
  const root = document.documentElement;
  if (!root) return;
  let mine = document.getElementById('reader-viewport');
  if (!mine) {
    mine = make('meta', 'reader-viewport');
    mine.setAttribute('name', 'viewport');
  }
  mine.setAttribute('content', VIEWPORT);
  document.querySelectorAll('meta[name="viewport"]').forEach(m => { if (m !== mine) m.remove(); });
  const head = document.querySelector('head') || root;
  if (mine.parentNode !== head) head.appendChild(mine);
}
fixViewport();
document.addEventListener('DOMContentLoaded', fixViewport);

/* ---------- 状态 ---------- */
let W = 0, H = 0, Z = 1, page = 0, count = 1;
const originals = new Map();   // 元素 -> 原 style 属性
let background = null;         // 书自带的页面背景

function setStyle(el, prop, value) {
  if (!originals.has(el)) originals.set(el, el.getAttribute('style'));
  el.style.setProperty(prop, value, 'important');
}
function restore() {
  originals.forEach((style, el) => style === null ? el.removeAttribute('style') : el.setAttribute('style', style));
  originals.clear();
  ['reader-layout', 'reader-bg', 'reader-end'].forEach(id => { const e = document.getElementById(id); if (e) e.remove(); });
}
const content = () => Array.from(document.body.querySelectorAll('*'));

/* ---------- 基准样式与字体 ---------- */
const SONG = ['zw', 'st', 'stsong', 'stsongti', 'songti', 'songti sc', 'simsun', 'nsimsun', '宋体', '新宋体', '仿宋', 'fs', 'fangsong',
              'dk-songti', 'dk-fangsong', 'serif', '-webkit-standard', 'times', 'times new roman'];
const KAI = ['kt', 'kai', 'kaiti', 'kaiti sc', 'stkaiti', 'simkai', '楷体', '楷体_gb2312', 'dk-kaiti'];
const STOP = ['sans-serif', 'monospace', 'ht', 'hei', 'heiti', 'simhei', '黑体', '微软雅黑', 'dk-heiti', 'pingfang sc', '-apple-system', 'system-ui'];

function baseStyles(fontBase) {
  if (document.getElementById('reader-base')) return;
  const head = document.querySelector('head') || document.documentElement;
  const base = make('style', 'reader-base');
  base.textContent =
    `@font-face{font-family:"BookSong";src:url("${fontBase}BookSong.woff2") format("woff2");}` +
    `@font-face{font-family:"BookKai";src:url("${fontBase}BookKai.woff2") format("woff2");}` +
    'body{color:#333;}';
  head.insertBefore(base, head.firstChild);   // 放最前，书自带颜色优先
}

function embeddedFamilies() {
  const names = new Set();
  const visit = rules => {
    for (const r of rules) {
      if (r.type === CSSRule.FONT_FACE_RULE) {
        names.add(r.style.getPropertyValue('font-family').replace(/["']/g, '').trim().toLowerCase());
      } else if (r.styleSheet) {
        try { visit(r.styleSheet.cssRules); } catch (e) {}
      }
    }
  };
  for (const s of document.styleSheets) { try { visit(s.cssRules); } catch (e) {} }
  return names;
}

function remapFonts() {
  const embedded = embeddedFamilies();
  const pick = list => {
    for (const raw of list.split(',')) {
      const name = raw.replace(/["']/g, '').trim().toLowerCase();
      if (name === 'booksong' || name === 'bookkai') return null;
      if (SONG.includes(name)) return 'BookSong';
      if (KAI.includes(name)) return 'BookKai';
      if (STOP.includes(name) || embedded.has(name)) return null;  // 黑体或书内嵌字体：保持
    }
    return 'BookSong';
  };
  // 先全部读完再写，避免父元素改动污染子元素的计算值
  const plan = [];
  for (const el of [document.body, ...content()]) {
    if (!el.style) continue;
    const family = getComputedStyle(el).fontFamily;
    const target = pick(family);
    if (target) plan.push([el, `"${target}", ${family}`]);
  }
  plan.forEach(([el, v]) => setStyle(el, 'font-family', v));
}

/* ---------- 分页布局 ---------- */
function captureBackground() {
  for (const el of [document.body, document.documentElement]) {
    const s = getComputedStyle(el);
    if (s.backgroundImage !== 'none' || !/rgba\(0, 0, 0, 0\)|transparent/.test(s.backgroundColor)) {
      return { color: s.backgroundColor, image: s.backgroundImage, size: s.backgroundSize,
               position: s.backgroundPosition, repeat: s.backgroundRepeat };
    }
  }
  return null;
}

function layoutStyles(o) {
  const z = o.zoom, px = v => (v / z) + 'px';
  const style = make('style', 'reader-layout');
  style.textContent = `
html{margin:0!important;padding:0!important;width:${o.w}px!important;height:${o.h}px!important;
 font-size:13.8px!important;-webkit-text-size-adjust:100%!important;text-size-adjust:100%!important;
 background:${o.dark ? '#141414' : '#fff'}!important;columns:auto!important;}
body{zoom:${z};margin:0!important;max-width:none!important;min-width:0!important;min-height:0!important;max-height:none!important;
 box-sizing:border-box!important;width:${px(o.w)}!important;height:${px(o.h)}!important;
 padding:${px(o.top)} ${px(o.side)} ${px(o.bottom)} ${px(o.side)}!important;
 column-width:${px(o.w - 2 * o.side)}!important;column-gap:${px(2 * o.side)}!important;column-fill:auto!important;
 overflow:visible!important;background:transparent!important;line-height:1.7!important;overflow-wrap:break-word;}
p{margin-bottom:0.4em!important;orphans:1;widows:1;}
*{-webkit-user-select:none!important;user-select:none!important;-webkit-touch-callout:none!important;}
img,svg,video{max-width:100%!important;max-height:${px(o.h - o.top - o.bottom)}!important;object-fit:contain;break-inside:avoid;}
table,figure,tr{break-inside:avoid;}
h1,h2,h3,h4{break-after:avoid;}
.duokan-footnote-content{display:none!important;}`;
  (document.querySelector('head') || document.documentElement).appendChild(style);
}

function addBackground(o) {
  if (!background) return;
  const layer = make('div', 'reader-bg');
  const s = layer.style;
  s.cssText = `position:fixed;left:0;top:0;width:${o.w}px;height:${o.h}px;z-index:-1;pointer-events:none;margin:0;padding:0;`;
  s.backgroundColor = o.dark ? darken(background.color, false) : background.color;
  if (background.image !== 'none') {
    const veil = o.dark ? 'linear-gradient(rgba(0,0,0,.78),rgba(0,0,0,.78)), ' : '';
    const lead = v => o.dark ? v + ', ' : '';
    s.backgroundImage = veil + background.image;
    s.backgroundSize = lead('100% 100%') + background.size;
    s.backgroundPosition = lead('0% 0%') + background.position;
    s.backgroundRepeat = lead('no-repeat') + background.repeat;
  }
  document.documentElement.appendChild(layer);
}

/* ---------- 深色：逐元素取互补色，图片不动 ---------- */
function darken(css, isText) {
  const m = css.match(/^rgba?\(([^)]+)\)/);
  if (!m) return css;
  const v = m[1].split(/[ ,\/]+/).filter(Boolean).map(Number);
  const base = isText ? 0.76 : 0.92, k = isText ? 0.62 : 0.84;
  const f = c => Math.round(255 * Math.max(0, base - k * c / 255));
  return `rgba(${f(v[0])}, ${f(v[1])}, ${f(v[2])}, ${v.length > 3 ? v[3] : 1})`;
}

function applyDark() {
  const plan = [];
  const sides = ['top', 'right', 'bottom', 'left'];
  for (const el of [document.body, ...content()]) {
    if (!el.style || el.namespaceURI !== XHTML) continue;
    const s = getComputedStyle(el);
    plan.push([el, 'color', darken(s.color, true)]);
    if (s.backgroundColor !== 'rgba(0, 0, 0, 0)') plan.push([el, 'background-color', darken(s.backgroundColor, false)]);
    for (const side of sides) {
      if (parseFloat(s.getPropertyValue(`border-${side}-width`)) > 0) {
        plan.push([el, `border-${side}-color`, darken(s.getPropertyValue(`border-${side}-color`), true)]);
      }
    }
    // 大块背景图（卡片）压暗；小装饰条保持原样
    if (el !== document.body && s.backgroundImage !== 'none' && el.getBoundingClientRect().height > 160) {
      plan.push([el, 'background-image', 'linear-gradient(rgba(0,0,0,.78),rgba(0,0,0,.78)), ' + s.backgroundImage]);
      plan.push([el, 'background-size', '100% 100%, ' + s.backgroundSize]);
      plan.push([el, 'background-position', '0% 0%, ' + s.backgroundPosition]);
      plan.push([el, 'background-repeat', 'no-repeat, ' + s.backgroundRepeat]);
    }
  }
  plan.forEach(([el, p, v]) => setStyle(el, p, v));
}

/* ---------- 坐标 ---------- */
// 部分 WebKit 版本在 CSS zoom 下返回未缩放坐标，用 body 宽度自校准
const factor = () => { const r = document.body.getBoundingClientRect(); return r.width ? W / r.width : 1; };
const pageOfRect = (r, k) => Math.max(0, Math.floor((r.left * k + window.scrollX + 1) / W));

let index = null;   // 本次排版的文本节点与累计字数
function textIndex() {
  if (index) return index;
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const nodes = [], starts = [];
  let total = 0;
  while (walker.nextNode()) {
    const node = walker.currentNode;
    // 空白和隐藏的脚注内容不参与定位，但字数照算（与旧进度兼容）
    if (node.data.trim() && !node.parentElement.closest('.duokan-footnote-content, style, script')) {
      nodes.push(node);
      starts.push(total);
    }
    total += node.data.length;
  }
  index = { nodes, starts, total };
  return index;
}

function measure() {
  const end = document.getElementById('reader-end');
  if (end) end.remove();
  const k = factor();
  const range = document.createRange();
  range.selectNodeContents(document.body);
  let last = 0;
  for (const r of range.getClientRects()) {
    if (r.width > 0.5 && r.height > 0.5) last = Math.max(last, pageOfRect(r, k));
  }
  count = last + 1;
  const marker = make('div', 'reader-end');   // 撑出最后一页的完整宽度
  marker.style.cssText = `position:absolute;left:${count * W - 1}px;top:0;width:1px;height:1px;margin:0;padding:0;`;
  document.documentElement.appendChild(marker);
}

// 节点末尾所在页；没有矩形（不可见）返回 -1
function lastPageOf(node, range, k) {
  range.selectNodeContents(node);
  const rects = range.getClientRects();
  return rects.length ? pageOfRect(rects[rects.length - 1], k) : -1;
}

// 页码随文档顺序递增，二分查找，翻页时只量十几个节点
function offsetOfPage(target) {
  const { nodes, starts, total } = textIndex();
  const k = factor(), range = document.createRange();
  let lo = 0, hi = nodes.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    let probe = mid, p = -1;
    while (probe < hi && (p = lastPageOf(nodes[probe], range, k)) < 0) probe++;
    if (p < 0 || p >= target) hi = mid; else lo = probe + 1;
  }
  while (lo < nodes.length && lastPageOf(nodes[lo], range, k) < 0) lo++;
  if (lo >= nodes.length) return total;
  const node = nodes[lo];
  let a = 0, b = node.data.length - 1;
  while (a < b) {
    const mid = (a + b) >> 1;
    range.setStart(node, mid);
    range.setEnd(node, mid + 1);
    const rects = range.getClientRects();
    if (rects.length && pageOfRect(rects[rects.length - 1], k) >= target) b = mid; else a = mid + 1;
  }
  return starts[lo] + a;
}

function pageOfOffset(offset) {
  if (offset <= 0) return 0;   // 章首可能是整页图片
  const { nodes, starts } = textIndex();
  let lo = 0, hi = nodes.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (starts[mid] + nodes[mid].data.length <= offset) lo = mid + 1; else hi = mid;
  }
  if (lo >= nodes.length) return count - 1;
  const at = Math.max(0, offset - starts[lo]);
  const range = document.createRange();
  range.setStart(nodes[lo], at);
  range.setEnd(nodes[lo], at + 1);
  const rects = range.getClientRects();
  return rects.length ? pageOfRect(rects[rects.length - 1], factor()) : 0;
}

function pageOfFragment(id) {
  const el = document.getElementById(id) || document.getElementsByName(id)[0];
  if (!el) return 0;
  const rects = el.getClientRects();
  return pageOfRect(rects.length ? rects[0] : el.getBoundingClientRect(), factor());
}

/* ---------- 全屏页与出血 ---------- */
function fullscreenPage(o) {
  const media = document.body.querySelectorAll('img, svg');
  const only = media.length === 1 && !document.body.textContent.trim();
  if (!media.length || !(only || o.fullscreen)) return;
  const el = media[0];
  setStyle(document.body, 'padding', '0');
  for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
    setStyle(p, 'margin', '0'); setStyle(p, 'padding', '0'); setStyle(p, 'text-indent', '0');
  }
  setStyle(el, 'display', 'block'); setStyle(el, 'margin', '0');
  setStyle(el, 'width', (o.w / o.zoom) + 'px'); setStyle(el, 'height', (o.h / o.zoom) + 'px');
  setStyle(el, 'max-height', 'none'); setStyle(el, 'max-width', 'none');
}

function applyBleed(o) {
  const value = el => el ? getComputedStyle(el).getPropertyValue('--duokan-bleed').trim() : '';
  const targets = content().filter(el => el.style && value(el) && value(el) !== value(el.parentElement));
  for (const el of targets) {
    const flags = value(el);
    const k = factor(), r = el.getBoundingClientRect(), s = getComputedStyle(el);
    const x = r.left * k + window.scrollX - pageOfRect(r, k) * W;
    const y = r.top * k + window.scrollY;
    const ml = parseFloat(s.marginLeft) || 0, mr = parseFloat(s.marginRight) || 0, mt = parseFloat(s.marginTop) || 0;
    const left = flags.includes('left'), right = flags.includes('right');
    setStyle(el, 'text-indent', '0');
    setStyle(el, 'max-width', 'none');
    if (left) setStyle(el, 'margin-left', (ml - x / Z) + 'px');
    if (left && right) {
      setStyle(el, 'box-sizing', 'border-box');
      setStyle(el, 'width', (W / Z) + 'px');
      if (el.localName === 'img') setStyle(el, 'height', 'auto');
    } else if (right) {
      setStyle(el, 'margin-right', (mr - (W - x - r.width * k) / Z) + 'px');
    }
    if (flags.includes('top') && y <= o.top + 40) setStyle(el, 'margin-top', (mt - y / Z) + 'px');
  }
}

/* ---------- 等待资源 ---------- */
const within = (promise, ms) => Promise.race([promise, new Promise(done => setTimeout(done, ms))]);

async function resources() {
  document.body.getBoundingClientRect();   // 触发排版，让用到的内嵌字体开始加载
  const fonts = [document.fonts.load('16px BookSong', '中'), document.fonts.load('16px BookKai', '中')];
  await within(Promise.allSettled(fonts).then(() => document.fonts.ready), 2500);
  // load 事件后图片尺寸已确定，解码只影响首帧绘制，短等即可
  await within(Promise.allSettled(Array.from(document.images).map(i => i.decode())), 250);
}

// 等滚动真正上屏再切换视图，避免闪一下旧页
const painted = () => within(new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))), 80);

function pageFor(t) {
  if (t.type === 'last') return count - 1;
  if (t.type === 'fragment') return pageOfFragment(t.id);
  if (t.type === 'restore') return (t.count === count) ? t.page : pageOfOffset(t.offset);
  if (t.type === 'offset') return pageOfOffset(t.offset);
  return 0;
}

/* ---------- 对外接口 ---------- */
function goto(p) {
  page = Math.min(Math.max(0, p), count - 1);
  window.scrollTo(page * W, 0);
  return { page, count, offset: offsetOfPage(page) };
}

window.__reader = {
  async layout(o) {
    if (document.getElementsByTagName('parsererror').length || !document.body) return { parseError: true };
    fixViewport();
    window.scrollTo(0, 0);
    restore();
    index = null;
    W = o.w; H = o.h; Z = o.zoom;
    baseStyles(o.fontBase);
    background = captureBackground();
    layoutStyles(o);
    remapFonts();
    if (o.dark) applyDark();
    addBackground(o);
    fullscreenPage(o);
    await resources();
    applyBleed(o);
    measure();
    const result = goto(pageFor(o.target));
    await painted();
    return result;
  },
  // 已排好版的页面跳到指定位置（预加载命中、章内目录跳转）
  async jump(t) {
    const result = goto(pageFor(t));
    await painted();
    return result;
  },
  goto,
  hit(x, y) {
    const el = document.elementFromPoint(x, y);
    const a = el && el.closest('a');
    if (!a || !a.getAttribute('href')) return { kind: 'none' };
    const href = a.getAttribute('href');
    const note = a.classList.contains('duokan-footnote') || a.getAttribute('epub:type') === 'noteref';
    if (note && href.startsWith('#')) {
      const target = document.getElementById(decodeURIComponent(href.slice(1)));
      if (target) return { kind: 'note', text: target.textContent.trim() };
    }
    return { kind: 'link', href: a.href };
  }
};
})();
"""#
}
