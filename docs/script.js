'use strict';
const $ = id => document.getElementById(id), root = document.documentElement, calm = matchMedia('(prefers-reduced-motion: reduce)');

// The title falls letter by letter.
document.querySelector('h1').innerHTML = [...'Hackintosh'].map(c => `<span data-fall aria-hidden="true">${c}</span>`).join('');

// MARK: The styles. Every film starts and ends on the same desktop, so one runs into the next.

const styles = [
  ['Break', 'Everything falls. Grab the pieces and throw them, or open them right where they land.'],
  ['Black Hole', 'A hole opens in the middle of the screen and swallows the lot, wallpaper and all. (Sped up here.)'],
  ['Melt', 'Icons and windows go soft and drip into clear liquid. Then it all goes down the drain.'],
  ['Paper', 'Your desktop is crumpled into a ball. Get it in the Trash.'],
  ['Pixels', 'The screen turns into a little city of blocks. Click to blow holes in it.'],
];
const film = $('film');
let current = 0;
const file = n => styles[n][0].toLowerCase().replace(' ', '-') + '.mp4';
function show(n, play = true) {
  current = n;
  film.src = file(n);
  if (play) film.play().catch(() => { film.controls = true; });
  $('about').textContent = styles[n][1];
  [...$('styles').children].forEach((b, i) => b.setAttribute('aria-pressed', i === n));
}
styles.forEach(([name], n) => {
  const b = document.createElement('button');
  b.type = 'button'; b.textContent = name; b.dataset.fall = ''; b.onclick = () => show(n);
  $('styles').append(b);
});
film.onended = () => show((current + 1) % styles.length);
film.controls = calm.matches;
show(0, !calm.matches);

// MARK: Breaking the page. Solid boxes with spin and friction, after Box2D Lite.

let bodies = [], frame = 0, last = 0, held = null, clock = 0, mending = 0, lean = 0, steer = null;
const cross = (ax, ay, bx, by) => ax * by - ay * bx;

function body(el) {
  const r = el.getBoundingClientRect(), w = r.width, h = r.height, m = w * h / 1000;
  return { el, x: r.left + w / 2, y: r.top + h / 2, x0: r.left + w / 2, y0: r.top + h / 2, a: 0, vx: 0, vy: 0, va: 0, hw: w / 2, hh: h / 2, im: 0, ii: 0, m, i: m * (w * w + h * h) / 12, loose: false, wide: w > innerWidth * 0.7 };   // too wide to land: it falls off the screen
}
function loosen(b) {
  if (b.loose) return;
  const letter = b.el.matches('h1 span'), any = n => (Math.random() - 0.5) * n;
  Object.assign(b, { loose: true, im: 1 / b.m, ii: 1 / b.i, va: b.va + any(letter ? 7 : 1.4), vx: b.vx + any(letter ? 500 : 120), vy: letter ? b.vy - 200 * Math.random() : b.vy });
}
const wall = (x, y, hw, hh) => ({ x, y, a: 0, vx: 0, vy: 0, va: 0, hw, hh, im: 0, ii: 0, wall: true });

function corners(b) {
  const c = Math.cos(b.a), s = Math.sin(b.a);
  return [[1, 1], [-1, 1], [-1, -1], [1, -1]].map(([i, j]) => [b.x + c * b.hw * i - s * b.hh * j, b.y + s * b.hw * i + c * b.hh * j]);
}

/** Where two boxes touch: points, how deep, and the direction from p to q. */
function touch(p, q) {
  const reach = Math.hypot(p.hw, p.hh) + Math.hypot(q.hw, q.hh);
  if (!p.wall && !q.wall && Math.hypot(p.x - q.x, p.y - q.y) > reach) return [];
  let best = null;
  for (const [r, o, sign] of [[p, q, 1], [q, p, -1]]) {
    const c = Math.cos(r.a), s = Math.sin(r.a), far = corners(o);
    for (const [nx, ny, half, side] of [[c, s, r.hw, r.hh], [-c, -s, r.hw, r.hh], [-s, c, r.hh, r.hw], [s, -c, r.hh, r.hw]]) {
      const gap = Math.min(...far.map(([x, y]) => (x - r.x) * nx + (y - r.y) * ny)) - half;
      if (gap > 0) return [];
      if (!best || gap > best.gap + 0.05) best = { gap, nx, ny, half, side, r, far, sign };
    }
  }
  // The edge of the other box that faces this one, cut to this side's length.
  const { nx, ny, r, far, half, side, sign } = best, tx = -ny, ty = nx;
  const edge = far.map((v, i) => [v, far[(i + 1) % 4]]).sort((e, f) => {
    const depth = ([u, v]) => (u[0] + v[0]) * nx + (u[1] + v[1]) * ny;
    return depth(e) - depth(f);
  })[0];
  let [u, v] = edge;
  for (const k of [1, -1]) {
    const du = k * ((u[0] - r.x) * tx + (u[1] - r.y) * ty) - side, dv = k * ((v[0] - r.x) * tx + (v[1] - r.y) * ty) - side;
    if (du > 0 && dv > 0) return [];
    const cut = du / (du - dv), mid = [u[0] + (v[0] - u[0]) * cut, u[1] + (v[1] - u[1]) * cut];
    if (du > 0) u = mid; else if (dv > 0) v = mid;
  }
  return [u, v].map(([x, y]) => ({ p, q, x, y, nx: nx * sign, ny: ny * sign, gap: (x - r.x) * nx + (y - r.y) * ny - half, pn: 0, pt: 0 })).filter(c => c.gap <= 0);
}

function step(h) {
  const W = innerWidth, H = innerHeight, all = [...bodies, wall(W / 2, H + 500, W * 2, 500), wall(-500, 0, 500, H * 4), wall(W + 500, 0, 500, H * 4)], hits = [];
  for (const b of bodies) if (b.loose) { b.vx += 2400 * Math.sin(lean) * h; b.vy += 2400 * Math.cos(lean) * h; }
  if (held) {   // a stiff spring to the pointer
    const { b, lx, ly, x, y } = held, c = Math.cos(b.a), s = Math.sin(b.a), rx = c * lx - s * ly, ry = s * lx + c * ly;
    const k = 0.2 / h, jx = ((x - b.x - rx) * k - (b.vx - b.va * ry)) * b.m * 0.35, jy = ((y - b.y - ry) * k - (b.vy + b.va * rx)) * b.m * 0.35;
    b.vx += jx * b.im; b.vy += jy * b.im; b.va = (b.va + cross(rx, ry, jx, jy) * b.ii) * 0.97;
  }
  for (let i = 0; i < all.length; i++) for (let j = i + 1; j < all.length; j++) {
    const p = all[i], q = all[j];
    if (!p.im && !q.im || p.wide || q.wide) continue;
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
function advance(passed) {
  clock += passed;
  // The page rocks by itself at first, then leans towards the pointer.
  const want = clock < 1 ? 0 : clock < 5 ? 0.75 * Math.sin((clock - 1) * 2.3) : steer === null ? 0 : (steer / innerWidth - 0.5) * 1.5;
  lean += (want - lean) * Math.min(1, passed * 6);
  // The letters go first and knock the rest loose; whatever they miss lets go soon after.
  bodies.forEach((b, i) => { if (!b.loose && clock > (b.el.matches('h1 span') ? 0.09 * ((i * 7) % 10) : 1.3 + 0.03 * i)) loosen(b); });
  for (let i = 0; i < 4; i++) step(passed / 4);
}

function smash() {
  if (frame) return;
  clearTimeout(mending); mend();
  bodies = [...document.querySelectorAll('[data-fall]')].map(body).filter(b => b.y - b.hh < innerHeight && b.y + b.hh > 0);
  root.classList.add('broken');
  for (const b of bodies) b.el.style.transform = 'translate(0)';
  $('back').hidden = false; $('back').focus({ preventScroll: true });
  clock = lean = 0; steer = null; last = performance.now();
  frame = requestAnimationFrame(tick);
}
function mend() {
  for (const b of bodies) b.el.style.transform = '';
  root.classList.remove('broken', 'mending');
  bodies = [];
}
function restore() {
  if (!frame) return;
  cancelAnimationFrame(frame);
  frame = 0; held = null;
  root.classList.add('mending');
  for (const b of bodies) b.el.style.transform = 'translate(0) rotate(0)';
  $('back').hidden = true; $('break').focus({ preventScroll: true });
  mending = setTimeout(mend, 750);
}

$('break').onclick = smash;
$('back').onclick = restore;
addEventListener('keydown', e => { if (e.key === 'Escape') restore(); });
addEventListener('resize', restore);
addEventListener('pointerdown', e => {
  const b = frame && bodies.find(b => b.el === e.target.closest('[data-fall]'));
  if (!b) return;
  loosen(b);
  const c = Math.cos(-b.a), s = Math.sin(-b.a), dx = e.clientX - b.x, dy = e.clientY - b.y;
  held = { b, lx: c * dx - s * dy, ly: s * dx + c * dy, x: e.clientX, y: e.clientY };
});
addEventListener('pointermove', e => { if (e.pointerType === 'mouse' && !held) steer = e.clientX; if (held) { held.x = e.clientX; held.y = e.clientY; } });
for (const end of ['pointerup', 'pointercancel']) addEventListener(end, () => { held = null; });
// In pieces, the buttons and links are only things to throw.
addEventListener('click', e => { if (frame && e.target.closest('[data-fall]')) { e.preventDefault(); e.stopPropagation(); } }, true);
addEventListener('dragstart', e => { if (frame) e.preventDefault(); });
