// Builders shared by the pages: syntax colouring, editors, terminals,
// documentation pages, Mac windows, the menu bar, the dock and handwriting.
// Each returns an HTML string. Everything is drawn with HTML, CSS and SVG
// written for these pictures; there are no images, logos or web fonts.

// Park and Miller's generator, so every render is the same.
function rng(seed) {
  let s = seed;
  return () => (s = (s * 16807) % 2147483647) / 2147483647;
}

function esc(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

// Wraps text in a span of class cls, line by line, so a token that spans
// lines can still be split into lines.
function span(cls, text) {
  if (!cls) return esc(text);
  return text.split('\n').map((t) => (t ? `<span class="${cls}">${esc(t)}</span>` : '')).join('\n');
}

const LUA_KEYWORDS = new Set(('and break do else elseif end false for function goto if in local nil not or ' +
  'repeat return then true until while').split(' '));
const LUA_BUILTINS = new Set(('math string table ipairs pairs require setmetatable getmetatable error pcall ' +
  'tostring tonumber type select next rawget rawset print io os self').split(' '));

// Lua source to lines of HTML with token classes.
function luaLines(src) {
  const re = /(--\[\[[\s\S]*?\]\]|--[^\n]*)|("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|\[\[[\s\S]*?\]\])|(\b\d+(?:\.\d+)?\b)|([A-Za-z_][A-Za-z0-9_]*)|([\s\S])/g;
  let out = '';
  let m;
  let prev = '';
  while ((m = re.exec(src))) {
    if (m[1]) out += span('cm', m[1]);
    else if (m[2]) out += span('st', m[2]);
    else if (m[3]) out += span('nu', m[3]);
    else if (m[4]) {
      const w = m[4];
      const next = src[re.lastIndex];
      let cls = 'va';
      if (LUA_KEYWORDS.has(w)) cls = /^(if|then|else|elseif|for|while|do|return|break|repeat|until|end)$/.test(w) ? 'kc' : 'kw';
      else if (LUA_BUILTINS.has(w)) cls = 'bi';
      else if (next === '(' || prev === 'function') cls = 'fn';
      else if (/^[A-Z]/.test(w)) cls = 'ty';
      out += span(cls, w);
      prev = w;
      continue;
    } else out += esc(m[5]);
    if (m[5] && !/\s/.test(m[5]) && m[5] !== '.' && m[5] !== ':') prev = m[5];
  }
  return out.split('\n');
}

// Text with {cls:...} marks to HTML lines, for terminals and the note.
function markLines(text, prefix = 't-') {
  return text.split('\n').map((line) =>
    esc(line).replace(/\{(\w+):([^}]*)\}/g, (_, c, t) => `<span class="${prefix}${c}">${t}</span>`));
}

// The Markdown note, coloured as a light editor shows it.
function noteLines(text) {
  let front = 0;
  return text.split('\n').map((line) => {
    if (line === '---') {
      front++;
      return '<span class="md-punct">---</span>';
    }
    let html = esc(line).replace(/\{(red|yellow|blue):([^}]*)\}/g, (_, c, t) => `<span class="sq-${c}">${t}</span>`);
    if (front === 1) {
      html = html.replace(/^(<span class="sq-\w+">)?([\w-]+)(<\/span>)?:(.*)$/,
        (_, a, k, b, v) => `<span class="md-key">${a || ''}${k}${b || ''}</span><span class="md-punct">:</span><span class="md-val">${v}</span>`);
    } else if (line.startsWith('#')) {
      html = `<span class="md-head">${html}</span>`;
    }
    return html;
  });
}

// An editor: gutter with line numbers and the lines. opts: first (number
// of the first line), current (line with the cursor), cursor (column).
function editor(lines, opts = {}) {
  const first = opts.first || 1;
  const gutter = lines.map((_, i) => `<div class="${first + i === opts.current ? 'cur' : ''}">${first + i}</div>`).join('');
  const code = lines.map((l, i) => {
    const cur = first + i === opts.current;
    const caret = cur && opts.cursor != null ? `<span class="caret" style="left:${opts.cursor}ch"></span>` : '';
    return `<div class="line${cur ? ' cur' : ''}">${l || ' '}${caret}</div>`;
  }).join('');
  return `<div class="editor ${opts.cls || ''}"><div class="gutter">${gutter}</div><div class="code">${code}</div></div>`;
}

// A minimap: one thin bar per run of text, in the colour of its token.
function minimap(lines, colours) {
  const rows = lines.map((l, i) => {
    const div = document.createElement('div');
    div.innerHTML = l;
    let x = 0;
    let bars = '';
    const walk = (node, cls) => {
      for (const n of node.childNodes) {
        if (n.nodeType === 3) {
          for (const part of n.textContent.split(/(\s+)/)) {
            if (part.trim()) bars += `<rect x="${x * 1.2}" y="${i * 3}" width="${part.length * 1.2}" height="2" fill="${colours[cls] || colours.va}"/>`;
            x += part.length;
          }
        } else walk(n, n.className || cls);
      }
    };
    walk(div, 'pl');
    return bars;
  }).join('');
  return `<svg class="minimap" width="80" height="${lines.length * 3}">${rows}</svg>`;
}

const DARK = { kw: '#569cd6', kc: '#c586c0', st: '#ce9178', cm: '#6a9955', nu: '#b5cea8', fn: '#dcdcaa', va: '#9cdcfe', bi: '#4ec9b0', ty: '#4ec9b0', pl: '#d4d4d4' };

// A small line icon of the activity bar or the toolbars, drawn with SVG.
function icon(kind, size = 24, stroke = '#858585') {
  const s = `stroke="${stroke}" stroke-width="1.6" fill="none" stroke-linecap="round" stroke-linejoin="round"`;
  const shapes = {
    files: `<path ${s} d="M6 3h8l4 4v14H6z M14 3v4h4"/>`,
    search: `<circle ${s} cx="10" cy="10" r="6"/><path ${s} d="M15 15l6 6"/>`,
    branch: `<circle ${s} cx="7" cy="5" r="2"/><circle ${s} cx="7" cy="19" r="2"/><circle ${s} cx="17" cy="8" r="2"/><path ${s} d="M7 7v10 M17 10c0 4-10 3-10 7"/>`,
    run: `<path ${s} d="M7 4l12 8-12 8z"/>`,
    blocks: `<rect ${s} x="4" y="4" width="7" height="7"/><rect ${s} x="13" y="4" width="7" height="7"/><rect ${s} x="4" y="13" width="7" height="7"/><rect ${s} x="13" y="13" width="7" height="7"/>`,
    gear: `<circle ${s} cx="12" cy="12" r="3"/><path ${s} d="M12 2v3 M12 19v3 M2 12h3 M19 12h3 M5 5l2 2 M17 17l2 2 M5 19l2-2 M17 7l2-2"/>`,
    user: `<circle ${s} cx="12" cy="8" r="4"/><path ${s} d="M4 21c1-5 15-5 16 0"/>`,
    pen: `<path ${s} d="M4 20l4-1 11-11-3-3L5 16z M14 7l3 3"/>`,
    rect: `<rect ${s} x="4" y="6" width="16" height="12" rx="1"/>`,
    diamond: `<path ${s} d="M12 3l9 9-9 9-9-9z"/>`,
    ellipse: `<ellipse ${s} cx="12" cy="12" rx="9" ry="7"/>`,
    arrow: `<path ${s} d="M4 20L20 4 M11 4h9v9"/>`,
    line: `<path ${s} d="M4 20L20 4"/>`,
    text: `<path ${s} d="M5 5h14 M12 5v15"/>`,
    eraser: `<path ${s} d="M8 20h12 M4 15l9-9 6 6-7 7H8z"/>`,
    hand: `<path ${s} d="M8 12V5a1.5 1.5 0 013 0v6 M11 11V4a1.5 1.5 0 013 0v7 M14 11V5.5a1.5 1.5 0 013 0V14c0 4-3 7-6 7s-5-2-7-6l-1-3a1.5 1.5 0 012.6-1.4L8 13"/>`,
    lock: `<rect ${s} x="5" y="11" width="14" height="10" rx="2"/><path ${s} d="M8 11V8a4 4 0 018 0v3"/>`,
    image: `<rect ${s} x="3" y="5" width="18" height="14" rx="2"/><circle ${s} cx="9" cy="10" r="2"/><path ${s} d="M3 17l6-5 5 4 3-2 4 3"/>`,
    back: `<path ${s} d="M15 5l-7 7 7 7"/>`,
    fwd: `<path ${s} d="M9 5l7 7-7 7"/>`,
    reload: `<path ${s} d="M19 12a7 7 0 11-2-5 M19 4v4h-4"/>`,
    share: `<path ${s} d="M12 3v12 M7 8l5-5 5 5 M5 13v7h14v-7"/>`,
    plus: `<path ${s} d="M12 5v14 M5 12h14"/>`,
    sidebar: `<rect ${s} x="3" y="5" width="18" height="14" rx="2"/><path ${s} d="M9 5v14"/>`,
    list: `<path ${s} d="M8 6h12 M8 12h12 M8 18h12 M4 6h.01 M4 12h.01 M4 18h.01"/>`,
    folder: `<path ${s} d="M3 7h6l2 2h10v10H3z"/>`,
  };
  return `<svg width="${size}" height="${size}" viewBox="0 0 24 24">${shapes[kind] || ''}</svg>`;
}

// A Mac window: title bar with the three window buttons and a title.
// opts: x, y, w, h, title, cls (theme class), body (HTML), z, toolbar,
// square (no rounded corners or shadow: a capture of the window's inside),
// bar (a class of the title bar, such as browser).
function macWindow(opts) {
  const z = opts.z || 1;
  return `<div class="win ${opts.cls || ''}" style="left:${opts.x}px;top:${opts.y}px;width:${opts.w}px;height:${opts.h}px;z-index:${z}${opts.square ? ';border-radius:0;box-shadow:none' : ''}">
    <div class="titlebar ${opts.bar || ''}">${opts.lights === false ? '' : '<span class="lights"><i class="l-r"></i><i class="l-y"></i><i class="l-g"></i></span>'}<span class="title">${opts.title || ''}</span>${opts.toolbar || ''}</div>
    <div class="winbody">${opts.body || ''}</div></div>`;
}

// The code editor: activity bar, file tree, tabs, breadcrumbs, the code
// with a minimap, and the status bar.
function codeEditor(opts) {
  const lines = luaLines(opts.code);
  const tree = TREE.map(([depth, kind, name, flag]) => {
    const cls = flag === 'active' ? ' active' : '';
    const mark = kind === 'folder' ? `<b class="chev">${flag ? '&#x2304;' : '&#x203A;'}</b>` : '<b class="chev"></b>';
    const badge = kind === 'lua' ? '<i class="fi lua">L</i>' : kind === 'md' ? '<i class="fi md">M</i>' : kind === 'file' ? '<i class="fi">#</i>' : '';
    return `<div class="row${cls}" style="padding-left:${8 + depth * 12}px">${mark}${badge}${esc(name)}</div>`;
  }).join('');
  const tabs = opts.tabs.map((t, i) => `<div class="tab${i === 0 ? ' active' : ''}"><i class="fi lua">L</i>${t}<span class="x">${i === 0 ? '&#x2715;' : ''}</span></div>`).join('');
  return `<div class="ide">
    <div class="activity">${['files', 'search', 'branch', 'run', 'blocks'].map((k, i) => `<div class="act${i === 0 ? ' on' : ''}">${icon(k, 24, i === 0 ? '#d7d7d7' : '#858585')}</div>`).join('')}
      <div class="act bottom">${icon('user')}</div><div class="act">${icon('gear')}</div></div>
    <div class="sidebar"><div class="side-title">EXPLORER</div>${tree}</div>
    <div class="main">
      <div class="tabs">${tabs}</div>
      <div class="crumbs">app &#x203A; kobodraw.koplugin &#x203A; <i class="fi lua">L</i>${opts.tabs[0]} &#x203A; ${opts.crumb || ''}</div>
      <div class="editor-wrap">${editor(lines, { first: opts.first, current: opts.current, cursor: opts.cursor, cls: 'dark' })}${minimap(lines, DARK)}</div>
    </div>
    <div class="statusbar"><span>&#x2387; bench-pictures</span><span>&#x21bb;</span><span>&#x2297; 0 &#x26A0; 0</span><span class="right">Ln ${opts.current}, Col ${(opts.cursor || 0) + 1}</span><span>Spaces: 4</span><span>UTF-8</span><span>LF</span><span>Lua</span></div>
  </div>`;
}

// A terminal: lines with {cls:...} colours, and a block cursor at the end.
function terminal(text, opts = {}) {
  const lines = markLines(text);
  lines[lines.length - 1] += '<span class="t-cursor"> </span>';
  return `<div class="term ${opts.cls || ''}">${lines.map((l) => `<div>${l || ' '}</div>`).join('')}</div>`;
}

// Minimal Markdown: headings, paragraphs, lists (nested by two spaces).
function md(src) {
  const inline = (t) => esc(t)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\b([a-z_]+[:.][a-z_]+\([^)]*\))/g, '<code>$1</code>')
    .replace(/(\{"t":[^}]*\})/g, '<code>$1</code>')
    .replace(/(&lt;[a-z-]+&gt;\/[\w\/.&;-]+)/g, '<code>$1</code>');
  const out = [];
  let list = 0;
  const close = (to) => { while (list > to) { out.push('</ul>'); list--; } };
  for (const line of src.split('\n')) {
    const h = line.match(/^(#+) (.*)/);
    const li = line.match(/^( *)- (.*)/);
    if (h) { close(0); out.push(`<h${h[1].length === 2 ? 1 : 2}>${inline(h[2])}</h${h[1].length === 2 ? 1 : 2}>`); }
    else if (li) {
      const depth = li[1].length / 2 + 1;
      while (list < depth) { out.push('<ul>'); list++; }
      close(depth);
      out.push(`<li>${inline(li[2])}</li>`);
    } else if (line.trim()) { close(0); out.push(`<p>${inline(line)}</p>`); }
  }
  close(0);
  return out.join('\n');
}

// A documentation site: top bar, navigation, the page and its contents.
function docsPage(opts) {
  const nav = opts.nav.map(([name, on]) => `<div class="nav-item${on ? ' on' : ''}">${name}</div>`).join('');
  const toc = opts.toc.map((t, i) => `<div class="${i === 0 ? 'on' : ''}">${t}</div>`).join('');
  return `<div class="docs ${opts.cls || ''}">
    <div class="topbar"><span class="brand"><span class="mark"></span>kobo-draw</span><span class="links"><span class="on">Guide</span><span>Plugin</span><span>Hub</span><span>Spoon</span><span>Releases</span></span><span class="search">Search the docs<kbd>/</kbd></span></div>
    <div class="cols"><div class="nav">${opts.navTitle ? `<div class="nav-title">${opts.navTitle}</div>` : ''}${nav}</div>
      <div class="page"><div class="crumbs2">${opts.crumbs}</div>${md(opts.md)}${opts.extra || ''}</div>
      <div class="toc"><div class="toc-title">On this page</div>${toc}</div></div></div>`;
}

// The menu bar: a plain round mark (no logo), the app's menus, status icons
// and the clock.
function menuBar(app, menus, clock) {
  return `<div class="menubar"><span class="apple"></span><b>${app}</b>${menus.map((m) => `<span>${m}</span>`).join('')}
    <span class="status"><svg width="18" height="12" viewBox="0 0 18 12"><rect x="0.5" y="0.5" width="15" height="11" rx="3" fill="none" stroke="currentColor"/><rect x="2" y="2" width="10" height="8" rx="1.5" fill="currentColor"/><rect x="16.3" y="4" width="1.5" height="4" rx="0.7" fill="currentColor"/></svg>
    <svg width="16" height="12" viewBox="0 0 16 12"><path d="M8 11.5l2.2-2.6a3.2 3.2 0 00-4.4 0z M3.5 6.6a6.5 6.5 0 019 0l-1.4 1.6a4.4 4.4 0 00-6.2 0z M1 3.7a10 10 0 0114 0l-1.4 1.6a7.9 7.9 0 00-11.2 0z" fill="currentColor"/></svg>
    <svg width="14" height="14" viewBox="0 0 24 24"><circle cx="10" cy="10" r="6" fill="none" stroke="currentColor" stroke-width="2.4"/><path d="M15 15l6 6" stroke="currentColor" stroke-width="2.4"/></svg>
    <span>${clock}</span></span></div>`;
}

// The dock: rounded squares with gradients and plain white shapes, made up
// for these pictures, and a dot under the running apps.
function dock(n, seed, size) {
  const rnd = rng(seed);
  const glyphs = [
    '<circle cx="50" cy="50" r="22" fill="none" stroke="#fff" stroke-width="8"/>',
    '<rect x="28" y="28" width="44" height="44" rx="8" fill="none" stroke="#fff" stroke-width="8"/>',
    '<path d="M30 70L50 28l20 42z" fill="#fff"/>',
    '<path d="M28 36h44M28 50h44M28 64h30" stroke="#fff" stroke-width="8" stroke-linecap="round"/>',
    '<path d="M34 30l-12 20 12 20M66 30l12 20-12 20" fill="none" stroke="#fff" stroke-width="8" stroke-linecap="round"/>',
    '<circle cx="50" cy="50" r="10" fill="#fff"/><circle cx="50" cy="50" r="26" fill="none" stroke="#fff" stroke-width="5"/>',
    '<path d="M30 66l26-36 14 10-26 36H30z" fill="#fff"/>',
    '<path d="M26 40h48v30H26z M38 40v-8h24v8" fill="none" stroke="#fff" stroke-width="7"/>',
    '<path d="M50 24l8 18 20 2-15 13 5 19-18-10-18 10 5-19-15-13 20-2z" fill="#fff"/>',
    '<path d="M28 50a22 22 0 1044 0a22 22 0 10-44 0M50 28v22l14 10" fill="none" stroke="#fff" stroke-width="7"/>',
    '<rect x="26" y="32" width="48" height="36" rx="5" fill="none" stroke="#fff" stroke-width="7"/><path d="M26 36l24 18 24-18" fill="none" stroke="#fff" stroke-width="6"/>',
    '<path d="M30 30h40v40H30z M30 50h40M50 30v40" fill="none" stroke="#fff" stroke-width="6"/>',
  ];
  let icons = '';
  for (let i = 0; i < n; i++) {
    const h1 = Math.floor(rnd() * 360);
    const h2 = (h1 + 20 + Math.floor(rnd() * 50)) % 360;
    const sep = i === n - 3 ? '<span class="dock-sep"></span>' : '';
    icons += `${sep}<span class="dock-icon" style="width:${size}px;height:${size}px"><svg viewBox="0 0 100 100" width="${size}" height="${size}">
      <defs><linearGradient id="g${seed}_${i}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="hsl(${h1},70%,62%)"/><stop offset="1" stop-color="hsl(${h2},75%,42%)"/></linearGradient></defs>
      <rect x="4" y="4" width="92" height="92" rx="22" fill="url(#g${seed}_${i})"/>${glyphs[i % glyphs.length]}</svg>${rnd() < 0.4 ? '<i class="run-dot"></i>' : ''}</span>`;
  }
  return `<div class="dock">${icons}</div>`;
}

// Handwriting: words of loops along a line, like quick cursive, as an SVG
// path. Returns { d, end } where end is the x after the last word.
function handwriting(rnd, x0, y0, width, size) {
  let d = '';
  let x = x0;
  while (x < x0 + width - size * 2) {
    const letters = 2 + Math.floor(rnd() * 6);
    const pts = [];
    let t = 0;
    const r = size * (0.35 + rnd() * 0.25);
    for (let i = 0; i < letters; i++) {
      const tall = rnd() < 0.25 ? 1.8 : 1;
      const steps = 10;
      for (let k = 0; k < steps; k++) {
        const a = t + (k / steps) * Math.PI * 2;
        const px = x + (a / (Math.PI * 2)) * size * 0.9 - r * Math.sin(a) * 0.9;
        const py = y0 - (r * tall) * (1 - Math.cos(a)) * 0.8 + (rnd() - 0.5) * size * 0.06;
        pts.push([px, py]);
      }
      t += Math.PI * 2;
    }
    d += 'M' + pts.map((p) => p[0].toFixed(1) + ' ' + p[1].toFixed(1)).join(' L');
    x += letters * size * 0.9 + size * (0.6 + rnd() * 0.5);
  }
  return { d, end: x };
}

// Paragraphs of handwriting in a box.
function handwritingBlock(seed, x, y, w, lines, size, colour, widthPx = 2.2) {
  const rnd = rng(seed);
  let paths = '';
  for (let i = 0; i < lines; i++) {
    const lw = w * (i === lines - 1 ? 0.4 + rnd() * 0.3 : 0.75 + rnd() * 0.25);
    paths += handwriting(rnd, x + (rnd() - 0.5) * 6, y + i * size * 2.2, lw, size).d;
  }
  return `<path d="${paths}" fill="none" stroke="${colour}" stroke-width="${widthPx}" stroke-linecap="round" stroke-linejoin="round"/>`;
}

// A hand drawn rectangle: a slightly wobbly outline, twice, as Excalidraw
// draws one.
function sketchRect(rnd, x, y, w, h, colour, fill) {
  const j = () => (rnd() - 0.5) * 4;
  const one = () => `M${x + j()} ${y + j()} L${x + w + j()} ${y + j()} L${x + w + j()} ${y + h + j()} L${x + j()} ${y + h + j()} Z`;
  return `${fill ? `<rect x="${x}" y="${y}" width="${w}" height="${h}" fill="${fill}"/>` : ''}<path d="${one()} ${one()}" fill="none" stroke="${colour}" stroke-width="2" stroke-linejoin="round"/>`;
}

function sketchEllipse(rnd, cx, cy, rx, ry, colour) {
  let d = '';
  for (let k = 0; k < 2; k++) {
    const pts = [];
    for (let i = 0; i <= 40; i++) {
      const a = (i / 40) * Math.PI * 2 + k * 0.3;
      pts.push(`${(cx + (rx + (rnd() - 0.5) * 3) * Math.cos(a)).toFixed(1)} ${(cy + (ry + (rnd() - 0.5) * 3) * Math.sin(a)).toFixed(1)}`);
    }
    d += 'M' + pts.join(' L');
  }
  return `<path d="${d}" fill="none" stroke="${colour}" stroke-width="2"/>`;
}

function sketchArrow(rnd, x1, y1, x2, y2, colour) {
  const mx = (x1 + x2) / 2 + (rnd() - 0.5) * 30;
  const my = (y1 + y2) / 2 + (rnd() - 0.5) * 30;
  const a = Math.atan2(y2 - my, x2 - mx);
  const h = 14;
  const l = `${x2 - h * Math.cos(a - 0.45)} ${y2 - h * Math.sin(a - 0.45)}`;
  const r = `${x2 - h * Math.cos(a + 0.45)} ${y2 - h * Math.sin(a + 0.45)}`;
  return `<path d="M${x1} ${y1} Q${mx} ${my} ${x2} ${y2} M${l} L${x2} ${y2} L${r}" fill="none" stroke="${colour}" stroke-width="2" stroke-linecap="round"/>`;
}

// A browser's toolbar: back, forward, the address and a few buttons.
function browserBar(address) {
  return `<span class="tb-icons">${icon('sidebar', 18, '#6b6b70')}${icon('back', 18, '#6b6b70')}${icon('fwd', 18, '#b8b8bd')}</span>
    <span class="addr">${icon('lock', 12, '#6b6b70')}${address}</span>
    <span class="tb-right">${icon('reload', 16, '#6b6b70')}${icon('share', 18, '#6b6b70')}${icon('plus', 18, '#6b6b70')}</span>`;
}

// Fills the page and tells the renderer it is ready once the fonts are.
function build(html) {
  document.body.innerHTML = html;
  document.fonts.ready.then(() => { window.READY = true; });
}
