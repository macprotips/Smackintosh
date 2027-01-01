'use strict';
const $ = id => document.getElementById(id), root = document.documentElement, calm = matchMedia('(prefers-reduced-motion: reduce)');

// The title falls letter by letter.
document.querySelector('h1').innerHTML = [...'Smackintosh'].map(c => `<span data-fall aria-hidden="true">${c}</span>`).join('');

// Everything else that's written falls word by word.
for (const el of document.querySelectorAll('p, h2')) {
  const words = el.textContent.trim().split(/\s+/).map(word => Object.assign(document.createElement('span'), { className: 'word', textContent: word }));
  if (!el.closest('footer')) for (const w of words) w.dataset.fall = '';   // the footer is the ground
  el.replaceChildren(...words.flatMap((w, i) => i ? [' ', w] : [w]));
}

// MARK: The styles. Every film starts and ends on the same desktop, so one runs into the next.

const styles = ['Break', 'Black Hole', 'Melt', 'Paper', 'Pixels'];
const film = $('film');
let current = 0;
const file = n => styles[n].toLowerCase().replace(' ', '-') + '.mp4?3';
function show(n, play = true) {
  current = n;
  film.src = file(n);
  if (play) film.play().catch(() => { film.controls = true; });
  [...$('styles').children].forEach((b, i) => b.setAttribute('aria-pressed', i === n));
}
styles.forEach((name, n) => {
  const b = document.createElement('button');
  b.type = 'button'; b.textContent = name; b.dataset.fall = ''; b.onclick = () => show(n);
  $('styles').append(b);
});
film.onended = () => show((current + 1) % styles.length);
film.controls = calm.matches;
show(0, !calm.matches);

// MARK: Breaking the page, whichever film shows. Solid shapes with spin and friction, after Box2D Lite.

let bodies = [], frame = 0, last = 0, held = null, thrown = false, clock = 0, mending = 0, lean = 0, steer = null, ground = 0;
const cross = (ax, ay, bx, by) => ax * by - ay * bx;

/** A thing that can fall. `shape`: its corners around its middle, clockwise on screen; a box if left out. */
function body(el, x, y, w, h, shape) {
  const m = w * h / 1000, v = shape || [[-w / 2, -h / 2], [w / 2, -h / 2], [w / 2, h / 2], [-w / 2, h / 2]];
  return { el, x, y, x0: x, y0: y, a: 0, vx: 0, vy: 0, va: 0, v, r: Math.max(...v.map(p => Math.hypot(...p))), im: 0, ii: 0, m, i: m * (w * w + h * h) / 12,
    loose: false };
}
function boxed(el) {
  const r = el.getBoundingClientRect();
  return body(el, r.left + r.width / 2, r.top + r.height / 2, r.width, r.height * (el.className === 'word' ? 0.7 : 1));   // a word without the space between lines
}
function loosen(b) {
  if (b.loose) return;
  const letter = b.el.matches('h1 span'), any = n => (Math.random() - 0.5) * n;
  Object.assign(b, { loose: true, im: 1 / b.m, ii: 1 / b.i, va: b.va + any(letter ? 7 : 1.4), vx: b.vx + any(letter ? 500 : 120), vy: letter ? b.vy - 200 * Math.random() : b.vy });
}
const wall = (x, y, w, h) => ({ ...body(null, x, y, w, h), wall: true });
function place(b) {
  const c = Math.cos(b.a), s = Math.sin(b.a);
  b.at = b.v.map(([x, y]) => [b.x + c * x - s * y, b.y + s * x + c * y]);
}

/** Where two shapes touch: points, how deep, and the direction from p to q. */
function touch(p, q) {
  if (!p.wall && !q.wall && Math.hypot(p.x - q.x, p.y - q.y) > p.r + q.r) return [];
  let best = null;
  for (const [r, o, sign] of [[p, q, 1], [q, p, -1]]) for (let i = 0; i < r.at.length; i++) {
    const a = r.at[i], b = r.at[(i + 1) % r.at.length], long = Math.hypot(b[0] - a[0], b[1] - a[1]), tx = (b[0] - a[0]) / long, ty = (b[1] - a[1]) / long;
    let gap = Infinity;
    for (const [x, y] of o.at) gap = Math.min(gap, (x - a[0]) * ty - (y - a[1]) * tx);
    if (gap > 0) return [];
    if (!best || gap > best.gap + 0.05) best = { gap, a, tx, ty, long, o, sign };
  }
  // The edge of the other shape that faces this one, cut to this edge's length.
  const { a, tx, ty, long, o, sign } = best, nx = ty, ny = -tx;
  let u, v, facing = Infinity;
  o.at.forEach((e, i) => {
    const f = o.at[(i + 1) % o.at.length], d = ((f[1] - e[1]) * nx - (f[0] - e[0]) * ny) / Math.hypot(f[0] - e[0], f[1] - e[1]);
    if (d < facing) [facing, u, v] = [d, e, f];
  });
  for (const past of [([x, y]) => -((x - a[0]) * tx + (y - a[1]) * ty), ([x, y]) => (x - a[0]) * tx + (y - a[1]) * ty - long]) {
    const du = past(u), dv = past(v);
    if (du > 0 && dv > 0) return [];
    const cut = du / (du - dv), mid = [u[0] + (v[0] - u[0]) * cut, u[1] + (v[1] - u[1]) * cut];
    if (du > 0) u = mid; else if (dv > 0) v = mid;
  }
  return [u, v].map(([x, y]) => ({ p, q, x, y, nx: nx * sign, ny: ny * sign, gap: (x - a[0]) * nx + (y - a[1]) * ny, pn: 0, pt: 0 })).filter(c => c.gap <= 0);
}

function step(h) {
  const W = innerWidth, H = ground, all = [...bodies, wall(W / 2, H + 500, W * 4, 1000), wall(-500, 0, 1000, H * 8), wall(W + 500, 0, 1000, H * 8)], hits = [];
  all.forEach(place);
  for (const b of bodies) if (b.loose) { b.vx += 2400 * Math.sin(lean) * h; b.vy += 2400 * Math.cos(lean) * h; }
  if (held) {   // a stiff spring to the pointer
    const { b, lx, ly, x, y } = held, c = Math.cos(b.a), s = Math.sin(b.a), rx = c * lx - s * ly, ry = s * lx + c * ly;
    const k = 0.2 / h, jx = ((x - b.x - rx) * k - (b.vx - b.va * ry)) * b.m * 0.35, jy = ((y - b.y - ry) * k - (b.vy + b.va * rx)) * b.m * 0.35;
    b.vx += jx * b.im; b.vy += jy * b.im; b.va = (b.va + cross(rx, ry, jx, jy) * b.ii) * 0.97;
  }
  for (let i = 0; i < all.length; i++) for (let j = i + 1; j < all.length; j++) {
    const p = all[i], q = all[j];
    if (!p.im && !q.im) continue;
    const found = touch(p, q);
    if (found.length) { for (const b of [p, q]) if (!b.wall && !b.loose) loosen(b); }
    hits.push(...found);
  }
  for (const c of hits) {
    const { p, q, nx, ny } = c;
    c.ax = c.x - p.x; c.ay = c.y - p.y; c.bx = c.x - q.x; c.by = c.y - q.y;
    const mass = (x, y) => 1 / (p.im + q.im + p.ii * cross(c.ax, c.ay, x, y) ** 2 + q.ii * cross(c.bx, c.by, x, y) ** 2);
    c.mn = mass(nx, ny); c.mt = mass(-ny, nx);
    const into = speed(c, nx, ny);
    c.want = Math.min(500, 0.15 / h * Math.max(0, -c.gap - 0.6)) + (into < -140 ? -into * 0.28 : 0);
  }
  for (let n = 0; n < 12; n++) for (const c of hits) {
    const was = c.pn;
    c.pn = Math.max(0, was + (c.want - speed(c, c.nx, c.ny)) * c.mn);
    push(c, c.nx, c.ny, c.pn - was);
    const slid = c.pt, most = 0.45 * c.pn;
    c.pt = Math.max(-most, Math.min(most, slid - speed(c, -c.ny, c.nx) * c.mt));
    push(c, -c.ny, c.nx, c.pt - slid);
  }
  for (const b of bodies) if (b.loose) {
    if (Math.hypot(b.vx, b.vy) < 14 && Math.abs(b.va) < 0.05 && b !== held?.b) { b.vx *= 0.6; b.vy *= 0.6; b.va *= 0.6; }
    b.x += b.vx * h; b.y += b.vy * h; b.a += b.va * h;
  }
}
/** How fast q leaves p at a contact, along a direction. */
function speed({ p, q, ax, ay, bx, by }, x, y) {
  return (q.vx - q.va * by - p.vx + p.va * ay) * x + (q.vy + q.va * bx - p.vy - p.va * ax) * y;
}
function push({ p, q, ax, ay, bx, by }, x, y, j) {
  p.vx -= x * j * p.im; p.vy -= y * j * p.im; p.va -= cross(ax, ay, x, y) * j * p.ii;
  q.vx += x * j * q.im; q.vy += y * j * q.im; q.va += cross(bx, by, x, y) * j * q.ii;
}

function tick(now) {
  frame = requestAnimationFrame(tick);
  const passed = Math.min(0.033, (now - last) / 1000);
  last = now;
  advance(passed);
  for (const b of bodies) if (b.loose) b.el.style.transform = `translate(${b.x - b.x0}px, ${b.y - b.y0}px) rotate(${b.a}rad)`;
}
/** The page rocks by itself at first, then leans towards the pointer. */
function rock(passed) {
  clock += passed;
  const want = clock < 0.7 ? 0 : clock < 4.8 ? 0.75 * Math.sin((clock - 0.7) * 2.3) : steer === null ? 0 : (steer / innerWidth - 0.5) * 1.5;
  lean += (want - lean) * Math.min(1, passed * 6);
}
function advance(passed) {
  rock(passed);
  // The letters go first and knock the rest loose; whatever they miss lets go right after.
  bodies.forEach((b, i) => { if (!b.loose && clock > (b.el.matches('h1 span') ? 0.03 * ((i * 7) % 11) : 0.35 + 0.04 * ((i * 7) % 13))) loosen(b); });
  for (let i = 0; i < 4; i++) step(passed / 4);
}

// MARK: The desktop, in pieces

const screen = document.querySelector('.screen'), first = new Image();
let layer = null;
first.src = 'desktop.jpg?2';

/** The part of a shape on one side of a line through (x, y): where (nx, ny) points. */
function cut(shape, x, y, nx, ny) {
  const out = [], side = ([a, b]) => (a - x) * nx + (b - y) * ny;
  shape.forEach((p, i) => {
    const q = shape[(i + 1) % shape.length], d = side(p), e = side(q);
    if (d >= 0) out.push(p);
    if (d * e < 0) out.push([p[0] + (q[0] - p[0]) * d / (d - e), p[1] + (q[1] - p[1]) * d / (d - e)]);
  });
  return out;
}
/** Shatters the screen from a point, like glass: cracks run outwards, and rings cross them. */
function shatter() {
  const box = screen.getBoundingClientRect(), W = box.width, H = box.height, rim = screen.clientLeft, dense = Math.min(2, devicePixelRatio || 1);
  const whole = document.createElement('canvas'), g = whole.getContext('2d');
  whole.width = W * dense; whole.height = H * dense; g.scale(dense, dense);
  g.beginPath(); g.roundRect(0, 0, W, H, parseFloat(getComputedStyle(screen).borderRadius)); g.clip();
  g.fillStyle = '#120c2b'; g.fillRect(0, 0, W, H);
  // A film that hasn't started yet may draw as black.
  g.drawImage(film.readyState > 1 && film.currentTime > 0 ? film : first, rim, rim, W - 2 * rim, H - 2 * rim);

  const x = W * (0.42 + 0.16 * Math.random()), y = H * 0.3, rays = 9, turn = Math.random(), shapes = [];
  const angle = k => (k + turn + 0.5 * Math.sin(k * 5.3 + turn * 9) * (k % rays ? 1 : 0)) * 2 * Math.PI / rays;
  for (let k = 0; k < rays; k++) {
    const from = angle(k), to = k === rays - 1 ? angle(0) + 2 * Math.PI : angle(k + 1), mid = (from + to) / 2, c = Math.cos(mid), s = Math.sin(mid);
    let part = cut(cut([[0, 0], [W, 0], [W, H], [0, H]], x, y, -Math.sin(from), Math.cos(from)), x, y, Math.sin(to), -Math.cos(to));
    for (const ring of [0.2, 0.42].map(d => W * d * (0.8 + 0.4 * Math.random()))) {
      shapes.push(cut(part, x + c * ring, y + s * ring, -c, -s));
      part = cut(part, x + c * ring, y + s * ring, c, s);
    }
    shapes.push(part);
  }
  layer = document.createElement('div');
  layer.className = 'shards'; layer.setAttribute('aria-hidden', 'true');
  const pieces = [];
  for (const shape of shapes) {
    let area = 0, cx = 0, cy = 0;
    shape.forEach(([a, b], i) => { const [c, d] = shape[(i + 1) % shape.length], k = a * d - c * b; area += k / 2; cx += (a + c) * k / 6; cy += (b + d) * k / 6; });
    cx /= area; cy /= area;
    if (box.top + cy > ground - 10 || box.top + cy < 0) continue;
    const xs = shape.map(p => p[0]), ys = shape.map(p => p[1]), l = Math.min(...xs), t = Math.min(...ys), w = Math.max(...xs) - l, h = Math.max(...ys) - t;
    if (area < 300 || area < 0.06 * (w * w + h * h)) continue;   // a sliver
    const el = document.createElement('canvas'), e = el.getContext('2d');
    el.width = Math.ceil(w * dense); el.height = Math.ceil(h * dense);
    e.scale(dense, dense); e.translate(-l, -t); e.drawImage(whole, 0, 0, W, H);
    e.beginPath(); shape.forEach(p => e.lineTo(...p)); e.closePath(); e.strokeStyle = 'rgba(255,255,255,.55)'; e.lineWidth = 2; e.stroke();   // the glass's edge
    el.dataset.fall = '';
    el.style.cssText = `left:${box.left + l}px;top:${box.top + t}px;width:${w}px;height:${h}px;transform-origin:${cx - l}px ${cy - t}px;clip-path:polygon(${shape.map(p => `${p[0] - l}px ${p[1] - t}px`)})`;
    layer.append(el);
    const b = body(el, box.left + cx, box.top + cy, Math.sqrt(area), Math.sqrt(area), shape.map(p => [p[0] - cx, p[1] - cy]));
    const far = Math.hypot(cx - x, cy - y) || 1, kick = 340 * Math.exp(-far / W * 2);
    loosen(b);
    Object.assign(b, { vx: (cx - x) / far * kick, vy: (cy - y) / far * kick - 60, va: (Math.random() - 0.5) * 3 });
    pieces.push(b);
  }
  document.body.append(layer);
  return pieces;
}

function smash() {
  if (frame) return;
  clearTimeout(mending); mend();
  film.pause();
  ground = Math.min(innerHeight, document.querySelector('footer').getBoundingClientRect().top);   // things land on the footer if it shows
  bodies = [...document.querySelectorAll('[data-fall]')].filter(el => el !== screen).map(boxed).filter(b => b.y - b.r < ground && b.y + b.r > 0);
  root.classList.add('broken');
  bodies.push(...shatter());
  for (const b of bodies) b.el.style.transform = 'translate(0)';
  $('back').hidden = false; $('back').focus({ preventScroll: true });
  clock = lean = 0; steer = null; last = performance.now();
  frame = requestAnimationFrame(tick);
}
function mend() {
  for (const b of bodies) b.el.style.transform = '';
  root.classList.remove('broken', 'mending');
  bodies = [];
  layer?.remove(); layer = null;
}
function restore() {
  if (!frame) return;
  cancelAnimationFrame(frame);
  frame = 0; held = null;
  root.classList.add('mending');
  for (const b of bodies) b.el.style.transform = 'translate(0) rotate(0)';
  $('back').hidden = true; $('break').focus({ preventScroll: true });
  mending = setTimeout(() => { mend(); if (!calm.matches) film.play().catch(() => {}); }, 750);
}

$('break').onclick = smash;
$('back').onclick = restore;
addEventListener('keydown', e => { if (e.key === 'Escape') restore(); });
addEventListener('resize', restore);
addEventListener('pointerdown', e => {
  thrown = false;
  const b = frame && bodies.find(b => b.el === e.target.closest('[data-fall]'));
  if (!b) return;
  loosen(b);
  const c = Math.cos(-b.a), s = Math.sin(-b.a), dx = e.clientX - b.x, dy = e.clientY - b.y;
  held = { b, lx: c * dx - s * dy, ly: s * dx + c * dy, x: e.clientX, y: e.clientY, from: [e.clientX, e.clientY] };
});
addEventListener('pointermove', e => { if (e.pointerType === 'mouse' && !held) steer = e.clientX; if (held) { held.x = e.clientX; held.y = e.clientY; thrown ||= Math.hypot(e.clientX - held.from[0], e.clientY - held.from[1]) > 10; } });
for (const end of ['pointerup', 'pointercancel']) addEventListener(end, () => { held = null; });
// In pieces, buttons are only things to throw. The download still works, unless it was just thrown.
addEventListener('click', e => { if (frame && e.target.closest('[data-fall]') && (!e.target.closest('a') || thrown && e.detail)) { e.preventDefault(); e.stopPropagation(); } }, true);
addEventListener('dragstart', e => { if (frame) e.preventDefault(); });
