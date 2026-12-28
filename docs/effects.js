'use strict';
// The styles besides Break, played on a picture of the page. Each is made with (page, layer) and has
// frame(seconds passed, pointer) and leave(0 to 1), which `takes` that many seconds to put the page back.
// `page`: W, H and ground (the floor) in points; dense; `things` (what falls, see-through elsewhere) and `base` (what stays), both canvases.

const effects = (() => {
  const ease = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t); };

  // MARK: Drawing

  const TRIANGLE = `#version 300 es
    void main() { gl_Position = vec4(gl_VertexID == 1 ? 3. : -1., gl_VertexID == 2 ? 3. : -1., 0, 1); }`;
  const HEAD = '#version 300 es\nprecision highp float; precision highp int;\n';

  function surface(page, layer, options) {
    const canvas = document.createElement('canvas');
    canvas.width = page.things.width; canvas.height = page.things.height;
    layer.append(canvas);
    const gl = canvas.getContext('webgl2', options);
    if (!gl) throw new Error('No WebGL');
    return gl;
  }
  function program(gl, vertex, fragment) {
    const p = gl.createProgram(), at = {};
    for (const [kind, text] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
      const s = gl.createShader(kind);
      gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(p, s);
    }
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getAttachedShaders(p).map(s => gl.getShaderInfoLog(s)).join('') + gl.getProgramInfoLog(p));
    return { p, set(values) {   // numbers and lists of 2, 3 or 4; whole numbers in `int`
      gl.useProgram(p);
      for (const k in values) {
        const v = values[k], u = at[k] ??= gl.getUniformLocation(p, k);
        if (k.startsWith('tex')) gl.uniform1i(u, v); else if (typeof v === 'number') gl.uniform1f(u, v);
        else if (k.endsWith('s')) gl.uniform4fv(u, v); else gl['uniform' + v.length + 'fv'](u, v);
      }
    } };
  }
  function picture(gl, unit, canvas, small = false) {
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    if (small) gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, small ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR);
  }
  /** Numbers for each corner or copy; `layout`: how many go to each attribute. */
  function numbers(gl, layout, each) {
    const b = gl.createBuffer(), stride = layout.reduce((a, n) => a + n, 0) * 4;
    gl.bindBuffer(gl.ARRAY_BUFFER, b);
    layout.reduce((at, n, i) => { gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, n, gl.FLOAT, false, stride, at); if (each) gl.vertexAttribDivisor(i, 1); return at + n * 4; }, 0);
    return (data, count) => { gl.bindBuffer(gl.ARRAY_BUFFER, b); gl.bufferData(gl.ARRAY_BUFFER, count === undefined ? data : data.subarray(0, count * stride / 4), gl.DYNAMIC_DRAW); };
  }
  function together(page) {
    const c = document.createElement('canvas');
    c.width = page.things.width; c.height = page.things.height;
    const g = c.getContext('2d');
    g.drawImage(page.base, 0, 0); g.drawImage(page.things, 0, 0);
    return c;
  }
  /** The page in cells of a size: red, green, blue and alpha of each. */
  function cells(canvas, wide, tall) {
    let from = canvas;
    for (;;) {   // halved again and again, so that nothing thin is skipped
      const w = Math.max(wide, Math.ceil(from.width / 2)), h = Math.max(tall, Math.ceil(from.height / 2)), done = from.width <= wide * 2 && from.height <= tall * 2;
      const c = document.createElement('canvas'), g = c.getContext('2d', { willReadFrequently: done });
      c.width = done ? wide : w; c.height = done ? tall : h;
      g.drawImage(from, 0, 0, c.width, c.height);
      if (done) return g.getImageData(0, 0, wide, tall).data;
      from = c;
    }
  }

  // MARK: Black Hole

  function hole(page, layer) {
    const { W, H, dense } = page, gl = surface(page, layer), small = Math.min(W, H), far = Math.hypot(W, H) / 2 * 1.15;
    const draw = program(gl, TRIANGLE, HEAD + `
      uniform sampler2D texThings, texBase; uniform vec2 size, middle; uniform float dense, time, radius, far; out vec4 color;
      float hash(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
      float noise(vec2 p) { vec2 i = floor(p), f = fract(p); f = f * f * (3. - 2. * f);
        return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y); }
      // What has flowed to d after an area \`eaten\` has gone in: it was further out, and further back round.
      vec4 flow(sampler2D page, vec2 d, float r, float eaten) {
        float was = sqrt(r * r + eaten), share = eaten / (was * was + far * far * .012), a = -(2.2 + .22 * time) * share;
        vec2 p = middle + mat2(cos(a), sin(a), -sin(a), cos(a)) * d * was / max(r, 1e-3);
        vec2 edge = smoothstep(vec2(-1.5), vec2(.5), p) * smoothstep(vec2(-1.5), vec2(.5), size - p);
        return texture(page, p / size) * edge.x * edge.y;
      }
      vec3 glow(float heat) { return vec3(1.25, .62, .26) * heat + vec3(.9, .8, .7) * heat * heat; }
      float disk(vec2 e) {   // hot gas, streaked by going round faster further in
        float r = length(e) / radius, turn = atan(e.y, e.x) + time * 5. / pow(max(r, 1.), 1.5);
        vec2 round = vec2(cos(turn), sin(turn));
        float streak = noise(vec2(r * 9., 3.)) * .5 + noise(vec2(r * 24., 20.) + round * 1.6) * .5 + noise(vec2(r * 5. + 9., 7.) + round * 2.2) * .5;
        return smoothstep(1.5, 1.95, r) * smoothstep(4.6, 1.9, r) * streak * streak * (1. + .55 * sin(atan(e.y, e.x) + 2.7));
      }
      void main() {
        vec2 p = vec2(gl_FragCoord.x, size.y * dense - gl_FragCoord.y) / dense, d = p - middle;
        float r = length(d), bent = max(r - radius * radius * 1.7 / max(r, 1.), 0.);
        vec2 to = d * bent / max(r, 1e-3);
        float goes = far * far * pow(time / 7.5, 2.4), later = far * far * pow(max(time - 3.6, 0.) / 7., 2.6);
        vec4 thing = flow(texThings, to, bent, goes), ground = flow(texBase, to, bent, later);
        vec3 c = ground.rgb * (1. - thing.a) + thing.rgb;
        float near = radius / max(r, 1.);
        c *= 1. - smoothstep(.22, .95, near);
        c += c * vec3(1., .35, .1) * smoothstep(.1, .5, near) * .7;
        float born = smoothstep(.6, 3.2, time), inside = smoothstep(radius + .8, radius - .8, r);
        vec2 q = mat2(cos(.2), -sin(.2), sin(.2), cos(.2)) * d;
        float gas = disk(vec2(q.x, q.y / .24)), front = smoothstep(-1., 1., q.y);
        float over = r / radius;   // the far side of the disk, bent up over the hole and under it
        float halo = smoothstep(1.02, 1.12, over) * exp(-(over - 1.1) * 3.6) * (.7 + .4 * noise(vec2(over * 18., 5.))) * (1. - .45 * q.x / max(r, 1.));
        c += glow(gas * (1. - front)) * born;
        c *= 1. - inside * smoothstep(0., .4, time);
        c += glow(halo * 1.15) * born * (1. - inside);
        c = mix(c, c * .35, clamp(gas * front, 0., 1.) * born) + glow(gas * front * 1.15) * born;
        color = vec4(c, 1);
      }`);
    picture(gl, 0, page.things); picture(gl, 1, page.base);
    let time = 0, x = W / 2, y = H * 0.46;
    return { takes: 0.8, frame(passed, pointer) {
      time += passed;
      if (pointer.down) { const k = Math.min(1, passed * 2.5); x += (pointer.x - x) * k; y += (pointer.y - y) * k; }
      const radius = small * 0.105 * ease(0, 9, time) + small * 0.03 * ease(0, 0.9, time) + 0.01;
      draw.set({ texThings: 0, texBase: 1, size: [W, H], middle: [x, y], dense, time, radius, far });
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }, leave(done) { layer.style.opacity = 1 - ease(0, 1, done); } };
  }

  // MARK: Melt. Particles that push each other apart, after Clavet, drawn as one liquid.

  function melt(page, layer) {
    const { W, H, dense, ground } = page, area = page.boxes.reduce((a, b) => a + b.w * b.h, 0);
    const gap = Math.max(8, Math.sqrt(area / 2600)), wide = Math.ceil(W / gap), tall = Math.ceil(H / gap), look = document.createElement('canvas');
    look.width = Math.round(wide * gap * dense); look.height = Math.round(tall * gap * dense);
    look.getContext('2d').drawImage(page.things, 0, 0);
    const ink = cells(look, wide, tall), spots = [], taken = new Set();
    for (const box of page.boxes) {
      const wait = 0.1 + Math.random() * 1.1, big = box.h > H * 0.25;
      for (let j = Math.max(0, Math.floor(box.y / gap)); j < Math.min(tall, (box.y + box.h) / gap); j++) for (let i = Math.max(0, Math.floor(box.x / gap)); i < Math.min(wide, (box.x + box.w) / gap); i++) {
        const k = j * wide + i, y = (j + 0.5) * gap, x = (i + 0.5) * gap;
        if (taken.has(k) || ink[k * 4 + 3] < 5 || y > ground) continue;
        taken.add(k);
        const up = 1 - (y - box.y) / box.h, wave = Math.sin(x / 47 + 1) + Math.sin(x / 19) * 0.5;
        spots.push({ x, y, k, at: wait + (big ? 0.1 + up * 1.3 + wave * 0.2 : up * 0.15 + 0.1 * Math.sin(x / 13)) });
      }
    }
    const n = spots.length, x = new Float32Array(n), y = new Float32Array(n), vx = new Float32Array(n), vy = new Float32Array(n), px = new Float32Array(n), py = new Float32Array(n);
    const tint = new Float32Array(n * 3), near = new Float32Array(n), press = new Float32Array(n), state = new Uint8Array(n), out = new Float32Array(n * 6);   // state: 0 still, 1 liquid, 2 gone
    spots.forEach((s, i) => { x[i] = s.x; y[i] = s.y; for (let c = 0; c < 3; c++) tint[i * 3 + c] = ink[s.k * 4 + c] / 255; });
    const reach = gap * 2, across = Math.ceil(W / reach) + 1, down = Math.ceil(H / reach) + 2, first = new Int32Array(across * down), next = new Int32Array(n);
    let pairs = new Int32Array(n * 40), close = new Float32Array(n * 20), time = 0, drain = 0;

    function step(h, lean, pointer) {
      const gx = 1900 * Math.sin(lean), gy = 1900 * Math.cos(lean);
      first.fill(-1);
      for (let i = 0; i < n; i++) {
        if (state[i] !== 1) continue;
        vx[i] += gx * h; vy[i] += gy * h;
        if (pointer.inside) {
          const dx = x[i] - pointer.x, dy = y[i] - pointer.y, d = dx * dx + dy * dy;
          if (d < 8100) { const k = (1 - d / 8100) * 0.12; vx[i] += (pointer.vx - vx[i]) * k * Math.min(1, Math.abs(pointer.vx) / 200 + (pointer.down ? 1 : 0)); vy[i] += (pointer.vy - vy[i]) * k * Math.min(1, Math.abs(pointer.vy) / 200 + (pointer.down ? 1 : 0)); }
        }
        if (drain) {   // the floor opens in the middle
          vx[i] += ((W / 2 - x[i]) * 3.2 - vx[i]) * Math.min(1, h * 5 * (0.3 + 0.7 * y[i] / ground)); vy[i] += 2600 * h;
          if (y[i] > ground + gap * 3) { state[i] = 2; continue; }
        }
        px[i] = x[i]; py[i] = y[i];
        x[i] += vx[i] * h; y[i] += vy[i] * h;
        const c = Math.min(across - 1, Math.max(0, x[i] / reach | 0)) + across * Math.min(down - 1, Math.max(0, y[i] / reach | 0));
        next[i] = first[c]; first[c] = i;
      }
      near.fill(0); press.fill(0);
      let count = 0;
      const most = close.length;
      for (let b = 0; b < down; b++) for (let a = 0; a < across; a++) for (let i = first[a + b * across]; i >= 0; i = next[i])
        for (let k = 0; k < 5; k++) {   // this cell and four of its neighbours, so each pair comes up once
          const ca = a + (k === 0 ? 0 : k === 1 ? 1 : k - 3), cb = b + (k < 2 ? 0 : 1);
          if (ca < 0 || ca >= across || cb >= down) continue;
          for (let j = k ? first[ca + cb * across] : next[i]; j >= 0; j = next[j]) {
            const dx = x[j] - x[i], dy = y[j] - y[i], d = dx * dx + dy * dy;
            if (d >= reach * reach || count >= most) continue;
            const q = 1 - Math.sqrt(d) / reach, q2 = q * q;
            press[i] += q2; press[j] += q2; near[i] += q2 * q; near[j] += q2 * q;
            pairs[count * 2] = i; pairs[count * 2 + 1] = j; close[count++] = q;
          }
        }
      const stiff = gap * 0.11, hard = gap * 0.22, stick = 0.03;
      const blend = 0.003 * Math.exp(-time / 2) + 0.0003;
      for (let c = 0; c < count; c++) {
        const i = pairs[c * 2], j = pairs[c * 2 + 1], q = close[c];
        let dx = x[j] - x[i], dy = y[j] - y[i], d = Math.hypot(dx, dy);
        if (d < 1e-3) { dx = Math.sin(i); dy = Math.cos(i); d = 1; }
        const p = Math.max(-0.35, (press[i] + press[j]) / 2 - 1.75) * stiff, move = Math.min(gap * 0.3, (p * q + (near[i] + near[j]) / 2 * hard * q * q) / 2) / d;
        const sx = (vx[j] - vx[i]) * stick * q * h, sy = (vy[j] - vy[i]) * stick * q * h;
        const mix = blend * q;   // the colours run into each other
        for (let k = 0; k < 3; k++) { const t = (tint[j * 3 + k] - tint[i * 3 + k]) * mix; tint[i * 3 + k] += t; tint[j * 3 + k] -= t; }
        x[i] -= dx * move - sx; y[i] -= dy * move - sy; x[j] += dx * move - sx; y[j] += dy * move - sy;
      }
      const edge = gap * 0.45, fastest = 2600;
      for (let i = 0; i < n; i++) if (state[i] === 1) {
        if (x[i] < edge) x[i] = edge + (i % 7) * 0.02; else if (x[i] > W - edge) x[i] = W - edge - (i % 7) * 0.02;
        if (y[i] > ground - edge && Math.abs(x[i] - W / 2) > drain * W * 0.24) y[i] = ground - edge - (i % 5) * 0.02;
        vx[i] = Math.max(-fastest, Math.min(fastest, (x[i] - px[i]) / h)); vy[i] = Math.max(-fastest, Math.min(fastest, (y[i] - py[i]) / h));
      }
    }

    const gl = surface(page, layer);
    if (!gl.getExtension('EXT_color_buffer_float') && !gl.getExtension('EXT_color_buffer_half_float')) throw new Error('No float pictures');
    const blob = program(gl, `#version 300 es
      layout(location = 0) in vec2 at; layout(location = 1) in vec4 ink; uniform vec2 size; uniform float gap, scale; flat out vec4 tint;
      void main() { tint = ink; gl_Position = vec4(at.x / size.x * 2. - 1., 1. - at.y / size.y * 2., 0, 1); gl_PointSize = 2. * gap * scale * (ink.a > .5 ? 2.3 : 1.1); }`, HEAD + `
      flat in vec4 tint; layout(location = 0) out vec4 paint; layout(location = 1) out vec4 amount;
      void main() { vec2 q = gl_PointCoord * 2. - 1.; float w = max(1. - dot(q, q), 0.); w *= w;
        paint = tint.a > .5 ? vec4(tint.rgb, 1) * w * w : vec4(0); amount = tint.a > .5 ? vec4(w, 0, 0, 0) : vec4(0, w, 0, 0); }`);
    const shine = program(gl, TRIANGLE, HEAD + `
      uniform sampler2D texThings, texBase, texPaint, texAmount; uniform vec2 size; uniform float dense, scale, floorY; out vec4 color;
      float deep(vec2 u) { return smoothstep(.55, 3.2, texture(texAmount, u).r); }
      float full(vec2 u) { return texture(texAmount, u).r + dot(texture(texPaint, u).rgb, vec3(.12)); }
      void main() {
        vec2 u = gl_FragCoord.xy / (size * dense), page = vec2(u.x, 1. - u.y), e = 1.5 / (size * scale);
        vec4 amount = texture(texAmount, u), paint = texture(texPaint, u);
        vec4 thing = texture(texThings, page) * smoothstep(.02, .2, amount.g);
        vec3 c = texture(texBase, page).rgb * (1. - thing.a) + thing.rgb;
        float wet = smoothstep(.62, .85, amount.r) * step(page.y * size.y, floorY);
        if (wet > 0.) {
          vec2 lean = vec2(deep(u + vec2(e.x, 0)) - deep(u - vec2(e.x, 0)), deep(u - vec2(0, e.y)) - deep(u + vec2(0, e.y)));   // x, and y down
          vec2 f = 7. / size, wave = vec2(full(u + vec2(f.x, 0)) - full(u - vec2(f.x, 0)), full(u - vec2(0, f.y)) - full(u + vec2(0, f.y)));
          float depth = deep(u);
          vec3 n = normalize(vec3(-lean * 1.6 - wave * .13 * depth, .6)), ink = paint.rgb / max(paint.a, 1e-4);
          ink = max(mix(vec3(dot(ink, vec3(.3, .59, .11))), ink, 1.45), 0.) * .86 + vec3(.085, .05, .17);
          vec3 through = texture(texBase, page + n.xy * -26. / size).rgb;
          float edge = 1. - n.z;
          vec3 body = mix(through, ink * mix(vec3(1), through, .25), mix(.55, .86, depth));   // clearer where it's thin
          body *= 1. + .5 * (-n.y * .75 - n.x * .4);
          float glint = pow(max(dot(n, normalize(vec3(-.42, -.62, .72))), 0.), 60.), soft = pow(max(dot(n, normalize(vec3(-.3, -.7, .7))), 0.), 9.);
          body += vec3(1., .98, .95) * (glint * .75 * (1. - .75 * step(.985, n.z)) + soft * .1 + smoothstep(.3, .9, edge) * max(-n.y, 0.) * .4);
          c = mix(c, body, wet);
        }
        color = vec4(c, 1);
      }`);
    picture(gl, 0, page.things); picture(gl, 1, page.base);
    const scale = Math.min(1, dense * 0.5), fw = Math.ceil(W * scale), fh = Math.ceil(H * scale), field = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, field);
    for (const i of [0, 1]) {
      const t = gl.createTexture();
      gl.activeTexture(gl.TEXTURE2 + i); gl.bindTexture(gl.TEXTURE_2D, t);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA16F, fw, fh);
      for (const k of ['WRAP_S', 'WRAP_T']) gl.texParameteri(gl.TEXTURE_2D, gl['TEXTURE_' + k], gl.CLAMP_TO_EDGE);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + i, gl.TEXTURE_2D, t, 0);
    }
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    const fill = numbers(gl, [2, 4]);
    gl.blendFunc(gl.ONE, gl.ONE);

    return { takes: 2.1, state, x, y, vx, vy, frame(passed, pointer, lean) {
      time += passed;
      for (let i = 0; i < n; i++) if (!state[i] && time > spots[i].at) { state[i] = drain ? 2 : 1; vy[i] = 30; }
      for (let i = 0; i < 2; i++) step(Math.max(passed, 1e-3) / 2, lean * 0.55, pointer);
      let count = 0;
      for (let i = 0; i < n; i++) {
        if (state[i] === 2) continue;
        out.set([x[i], y[i], tint[i * 3], tint[i * 3 + 1], tint[i * 3 + 2], state[i]], count++ * 6);
      }
      gl.bindFramebuffer(gl.FRAMEBUFFER, field); gl.viewport(0, 0, fw, fh); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.enable(gl.BLEND); blob.set({ size: [W, H], gap, scale }); fill(out, count); gl.drawArrays(gl.POINTS, 0, count); gl.disable(gl.BLEND);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.viewport(0, 0, gl.canvas.width, gl.canvas.height);
      shine.set({ texThings: 0, texBase: 1, texPaint: 2, texAmount: 3, size: [W, H], dense, scale, floorY: ground });
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }, leave(done) { drain = Math.max(0.01, ease(0, 0.25, done)); layer.style.opacity = 1 - ease(0.72, 1, done); } };
  }

  // MARK: Paper. A sheet folded over and over at random creases, then a ball with a Trash to land in.

  function paper(page, layer) {
    const { W, H, dense, ground } = page, small = Math.min(W, H), ball = Math.max(38, small * 0.105), G = 2400;
    const still = page.base; still.className = 'still'; layer.append(still);
    const can = { w: ball * 3.1, h: ball * 3.3, x: W + ball * 4, tilt: 0, spin: 0 };
    can.home = Math.min(W * 0.84, W - can.w * 0.62);
    const ribs = [...Array(9)].map((_, i) => { const a = (i - 4) / 4.6; return `<path d="M${50 + 41 * a} 14 L${50 + 32 * a} 100"/>`; }).join('');
    const part = (html, name) => { const d = document.createElement('div'); d.className = 'can ' + name; d.style.cssText = `width:${can.w}px;height:${can.h}px;left:0;top:${ground - can.h}px`; d.innerHTML = `<svg viewBox="0 0 100 106" width="100%" height="100%">${html}</svg>`; return d; };
    const back = part('<path d="M8 12 L18 100 Q50 110 82 100 L92 12 Z" fill="#1d1440" opacity=".2"/><ellipse cx="50" cy="12" rx="43" ry="6" fill="#1d1440" opacity=".3"/><path d="M7 12 Q50 0 93 12" fill="none" stroke="#fff" stroke-width="2.4" opacity=".75"/>', 'back-half');
    const front = part(`<defs><linearGradient id="sheen"><stop offset="0" stop-color="#fff" stop-opacity=".5"/><stop offset=".25" stop-color="#fff" stop-opacity=".2"/><stop offset=".7" stop-color="#1d1440" stop-opacity=".05"/><stop offset="1" stop-color="#1d1440" stop-opacity=".25"/></linearGradient></defs>
      <path d="M7 12 L17 100 Q50 110 83 100 L93 12 Q50 24 7 12 Z" fill="url(#sheen)"/><g stroke="#fff" stroke-opacity=".3" stroke-width="1.1" fill="none">${ribs}</g>
      <path d="M7 12 Q50 24 93 12" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round" opacity=".9"/><path d="M17 100 Q50 110 83 100" fill="none" stroke="#fff" stroke-width="2" opacity=".6"/>`, 'front-half');
    const shadow = document.createElement('div');
    shadow.style.cssText = `position:absolute;left:0;top:${ground - 9}px;width:${ball * 2}px;height:14px;border-radius:50%;background:radial-gradient(closest-side,rgba(29,20,64,.5),rgba(29,20,64,0))`;
    layer.append(shadow, back);
    const gl = surface(page, layer, { alpha: true, premultipliedAlpha: true, antialias: true });
    layer.append(front);

    // The creases: first across the sheet as it lies, then from all round.
    const N = 30, folds = new Float32Array(N * 4), ways = new Float32Array(N * 4), L = Math.hypot(W, H) / 2;
    let seed = Math.random() * 1000;
    const any = () => { seed = Math.sin(seed * 91.7 + 47.3) * 43758.5453 % 1; return Math.abs(seed); };
    for (let k = 0; k < N; k++) {
      const flat = k < 13, a = k * 2.4 + any() * 0.9, z = flat ? 0 : 1 - 2 * (k - 13 + 0.5) / (N - 13), r = Math.sqrt(1 - z * z);
      const d = [Math.cos(a) * r, Math.sin(a) * r, z], side = any() < 0.5 ? -1 : 1;
      let m = flat ? [0, 0, side] : [-d[1], d[0], (any() - 0.5) * 0.8];
      const dot = m[0] * d[0] + m[1] * d[1] + m[2] * d[2]; m = m.map((v, i) => v - dot * d[i]); const len = Math.hypot(...m); m = m.map(v => v / len * side);
      folds.set([...d, flat ? L * Math.pow(ball * 1.05 / L, (k + 0.6) / 13) * (0.85 + any() * 0.3) : ball * (0.76 + any() * 0.28)], k * 4);
      ways.set([...m, 2.35 + any() * 0.6], k * 4);
    }
    const sheet = program(gl, `#version 300 es
      precision highp float;
      layout(location = 0) in vec2 at; uniform vec2 size, middle; uniform vec4 folds[${N}], ways[${N}]; uniform float crumple, turn, ball, lift; out vec2 page; out vec3 place, own;
      void main() {
        page = at; vec3 p = vec3((at - .5) * size, 0);
        for (int k = 0; k < ${N}; k++) {
          float go = smoothstep(0., 1., (crumple * 1.35 - float(k) / ${N}.) / .35);
          float d = dot(p, folds[k].xyz) - folds[k].w;
          if (d > 0. && go > 0.) { float a = ways[k].w * go; p += d * ((cos(a) - 1.) * folds[k].xyz + sin(a) * ways[k].xyz); }
        }
        float r = max(length(p), .01), tight = smoothstep(.55, .95, crumple);   // pressed into a ball, with what's outermost on top
        vec3 way = p / r;
        float lumps = sin(way.x * 5. + way.y * 3.) * sin(way.y * 6. - way.z * 4. + 1.) * sin(way.z * 5. + way.x * 2. + 2.);
        p = mix(p, way * ball * (.9 + .09 * min(r / ball, 1.2) + .05 * lumps), tight);
        own = p / ball;
        p.xy = mat2(cos(turn), sin(turn), -sin(turn), cos(turn)) * p.xy;
        place = p;
        vec2 on = middle + p.xy * (1. + p.z / 4000.);
        gl_Position = vec4(on.x / size.x * 2. - 1., 1. - on.y / size.y * 2., -p.z / 3000., 1);
      }`, HEAD + `
      in vec2 page; in vec3 place, own; uniform sampler2D texThings; uniform float crumple, turn; uniform vec3 stock; out vec4 color;
      vec3 hash(vec3 p) { p = fract(p * vec3(.1031, .1030, .0973)); p += dot(p, p.yxz + 33.33); return fract((p.xxy + p.yxx) * p.zyx); }
      // The flat bits between the crinkles: which way each leans, and how near its edge is.
      vec4 facet(vec3 p) {
        vec3 cell = floor(p), in_ = fract(p), id = vec3(0); float a = 9., b = 9.;
        for (int x = -1; x < 2; x++) for (int y = -1; y < 2; y++) for (int z = -1; z < 2; z++) {
          vec3 o = vec3(x, y, z), h = hash(cell + o + 40.), d = o + h - in_; float l = dot(d, d);
          if (l < a) { b = a; a = l; id = h; } else if (l < b) b = l;
        }
        return vec4(id - .5, sqrt(b) - sqrt(a));
      }
      void main() {
        vec3 n = normalize(cross(dFdx(place), dFdy(place)) + vec3(0, 0, 1e-9)); if (n.z < 0.) n = -n;
        vec4 thing = texture(texThings, page);
        vec3 c = mix(stock, stock * .42 + vec3(.57, .56, .53), smoothstep(0., .5, crumple)) * (1. - thing.a) + thing.rgb;
        float light = .7 + .38 * max(dot(n, normalize(vec3(-.42, -.62, .66))), 0.), bent = smoothstep(0., .12, crumple), tight = smoothstep(.6, .95, crumple);
        vec4 big = facet(own * 2.6), little = facet(own * 5.5 + 7.);
        vec3 m = normalize(normalize(own) + big.xyz * 1.05 + little.xyz * .5);
        m.xy = mat2(cos(turn), sin(turn), -sin(turn), cos(turn)) * m.xy;
        float round = .5 + .62 * max(dot(m, normalize(vec3(-.42, -.62, .66))), 0.);
        round *= mix(.84, 1., smoothstep(0., .1, big.w)) * mix(.93, 1., smoothstep(0., .12, little.w)) * mix(.72, 1., smoothstep(0., .55, normalize(place).z));
        color = vec4(c * mix(1., mix(light, round, tight), bent), 1) * smoothstep(0., .02, crumple + thing.a);
      }`);
    const nx = 260, ny = Math.round(nx * Math.min(1.8, H / W)), points = new Float32Array((nx + 1) * (ny + 1) * 2), corners = new Uint32Array(nx * ny * 6);
    for (let j = 0, k = 0; j <= ny; j++) for (let i = 0; i <= nx; i++) { points[k++] = i / nx; points[k++] = j / ny; }
    for (let j = 0, k = 0; j < ny; j++) for (let i = 0; i < nx; i++) { const a = j * (nx + 1) + i, b = a + nx + 1; corners.set([a, a + 1, b, b, a + 1, b + 1], k); k += 6; }
    numbers(gl, [2])(points);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, corners, gl.STATIC_DRAW);
    picture(gl, 0, page.things);
    gl.enable(gl.DEPTH_TEST);

    let time = 0, crumple = 0, x = W / 2, y = H / 2, vx = 0, vy = 0, turn = 0, held = null, scored = false, from = null, was = false;
    const FOLD = 2.1;
    /** The can's sides and floor, as lines the ball can't cross. */
    const sides = () => [[-0.42, 1, -0.32, 0], [0.42, 1, 0.32, 0], [-0.32, 0.03, 0.32, 0.03]].map(l => [can.x + l[0] * can.w, ground - l[1] * can.h * 0.88, can.x + l[2] * can.w, ground - l[3] * can.h * 0.88]);
    function move(h) {
      vy += G * h;
      if (held) { vx = (held.x - x) * 14; vy = (held.y - y) * 14; }
      x += vx * h; y += vy * h;
      if (x < ball) { x = ball; vx = Math.abs(vx) * 0.5; } if (x > W - ball) { x = W - ball; vx = -Math.abs(vx) * 0.5; }
      if (y > ground - ball) { y = ground - ball; vy = vy > 90 ? -vy * 0.42 : 0; vx *= Math.exp(-h * 1.5); }
      if (time > FOLD + 0.8) for (const [ax, ay, bx, by] of sides()) {
        const dx = bx - ax, dy = by - ay, t = Math.min(1, Math.max(0, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy)));
        const ox = x - ax - dx * t, oy = y - ay - dy * t, d = Math.hypot(ox, oy) || 1, r = ball * 0.94;
        if (d >= r) continue;
        const nx = ox / d, ny = oy / d, into = vx * nx + vy * ny;
        x += nx * (r - d); y += ny * (r - d);
        if (into < 0) { vx -= nx * into * 1.35; vy -= ny * into * 1.35; can.spin -= nx * into * 0.0011; }
      }
      turn += vx / ball * h;
    }
    return { takes: 1.5, ball: () => ({ x, y, vx, vy, scored, can: can.x, r: ball }), frame(passed, pointer) {
      time += passed;
      if (!from) {
        crumple = Math.min(1, time / FOLD) ** 1.15;
        can.x = can.home + (W + can.w - can.home) * (1 - ease(FOLD - 0.3, FOLD + 0.6, time));
        const over = Math.hypot(pointer.x - x, pointer.y - y) < ball * 1.25;
        layer.style.cursor = held ? 'grabbing' : over && time > FOLD ? 'pointer' : '';
        if (pointer.down && !was && over && time > FOLD) held = { x, y, dx: pointer.x - x, dy: pointer.y - y, for: 0, far: 0, off: (pointer.x - x) / ball };
        if (held) {
          held.for += passed; held.far = Math.max(held.far, Math.hypot(pointer.x - held.dx - held.x, pointer.y - held.dy - held.y));
          if (held.far > 6) { held.x = pointer.x - held.dx; held.y = pointer.y - held.dy; }
          if (!pointer.down) {
            if (held.far <= 6 && held.for < 0.4) {   // a click pops it towards the can: further when hit on the far side
              const rise = Math.min(y - ball * 1.2, can.h * 1.15 + small * 0.12), up = Math.sqrt(2 * G * rise), fall = Math.sqrt(2 * Math.max(10, rise - (y - (ground - can.h * 0.9))) / G);
              const aim = Math.min(1.35, Math.max(0.65, 1 + (-held.off - 0.1) * 0.42));
              vy = -up; vx = scored ? (Math.random() - 0.7) * 500 : (can.x - x) / (up / G + fall) * (Math.abs(aim - 1) < 0.2 ? 1 : aim);
            }
            held = null;
          }
        }
        if (time > FOLD * 0.8) for (let i = 0; i < 6; i++) move(passed / 6);
        const inside = Math.abs(x - can.x) < can.w * 0.36 && y > ground - can.h * 0.7;
        if (inside && !scored) can.spin += 1.1 * Math.sign(vx || 1);
        scored = inside;
        can.spin += (-can.tilt * 190 - can.spin * 7) * passed; can.tilt += can.spin * passed;
      }
      was = pointer.down;
      const deg = can.tilt * 14;
      for (const half of [back, front]) half.style.transform = `translateX(${can.x - can.w / 2}px) rotate(${deg}deg)`;
      const high = Math.max(0, ground - ball - y);
      shadow.style.transform = `translateX(${x - ball}px) scaleX(${1 + high / 500})`; shadow.style.opacity = ease(0.8, 1, crumple) * Math.max(0, 1 - high / (small * 0.6));
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      sheet.set({ texThings: 0, size: [W, H], middle: [x, y], folds, ways, crumple, turn, ball, stock: page.paper });
      gl.drawElements(gl.TRIANGLES, corners.length, gl.UNSIGNED_INT, 0);
    }, leave(done) {
      from ??= { x, y, turn: Math.atan2(Math.sin(turn), Math.cos(turn)), crumple, can: can.x };
      const up = ease(0, 0.5, done), k = ease(0.05, 1, done);   // up out of the can, then it opens
      x = from.x + (W / 2 - from.x) * ease(0.15, 0.7, done); y = from.y + (H / 2 - from.y) * up; turn = from.turn * (1 - k);
      crumple = from.crumple * (1 - ease(0.25, 1, done));
      can.x = from.can + (W + can.w - from.can) * ease(0.3, 0.8, done);
    } };
  }

  // MARK: Pixels. The page gets coarser, then its pixels stand up and can be blown apart.

  function pixels(page, layer) {
    const { W, H, dense, ground } = page, cell = Math.max(9, Math.ceil(Math.sqrt(W * H / 5600))), wide = Math.ceil(W / cell), tall = Math.ceil(H / cell), n = wide * tall;
    const whole = together(page), look = document.createElement('canvas');
    look.width = Math.round(wide * cell * dense); look.height = Math.round(tall * cell * dense);
    const g = look.getContext('2d'); g.drawImage(page.things, 0, 0);
    const ink = cells(look, wide, tall), tallness = new Float32Array(n), height = new Float32Array(n), dug = new Float32Array(n), shade = new Float32Array(n);
    for (let k = 0; k < n; k++) {
      const [r, gr, b, a] = ink.subarray(k * 4, k * 4 + 4), lum = (r * 0.3 + gr * 0.59 + b * 0.11) / 255;
      tallness[k] = a / 255 * cell * (2.1 + 2.6 * lum) + cell * 0.12 * Math.abs(Math.sin(k * 12.9898) * 43758.5453 % 1);
    }
    const bits = [], heap = new Float32Array(Math.ceil(W / (cell * 0.55)) + 1), out = new Float32Array((n + 6000) * 8);
    const gl = surface(page, layer, { antialias: true });
    const block = program(gl, `#version 300 es
      precision highp float;
      layout(location = 0) in vec4 at; layout(location = 1) in vec4 more;   // at: middle x and y, bottom and top; more: size, spin, light, cell
      uniform sampler2D texPage; uniform vec2 size, tilt; uniform float cell, dense, wide; out vec3 paint;
      const vec3 C[8] = vec3[8](vec3(-1,-1,1), vec3(1,-1,1), vec3(1,1,1), vec3(-1,1,1), vec3(-1,-1,-1), vec3(1,-1,-1), vec3(1,1,-1), vec3(-1,1,-1));
      const int I[36] = int[36](0,1,2,0,2,3, 0,4,5,0,5,1, 1,5,6,1,6,2, 2,6,7,2,7,3, 3,7,4,3,4,0, 4,7,6,4,6,5);
      const float LIGHT[6] = float[6](1., .92, .6, .46, .8, .3);
      void main() {
        vec3 c = C[I[gl_VertexID]]; float s = more.y;
        vec2 q = mat2(cos(s), sin(s), -sin(s), cos(s)) * c.xy * more.x * .5;
        vec3 p = vec3(at.xy + q - size * .5, c.z > 0. ? at.w : at.z);
        float a = tilt.x, b = tilt.y, D = max(size.x, size.y) * 1.5;
        p = vec3(p.x * cos(a) + p.z * sin(a), p.y, p.z * cos(a) - p.x * sin(a));
        p = vec3(p.x, p.y * cos(b) + p.z * sin(b), p.z * cos(b) - p.y * sin(b));
        float w = (D - p.z) / D;
        gl_Position = vec4(p.x / size.x * 2., -p.y / size.y * 2., -p.z / D * w * .9, w);
        vec2 own = (vec2(mod(more.w, wide), floor(more.w / wide)) + .5) * cell / size;
        paint = textureLod(texPage, min(own, 1. - .5 * cell / size), log2(cell * dense)).rgb * LIGHT[gl_VertexID / 6] * more.z;
      }`, HEAD + 'in vec3 paint; out vec4 color; void main() { color = vec4(paint, 1); }');
    const coarse = program(gl, TRIANGLE, HEAD + `
      uniform sampler2D texPage; uniform vec2 size; uniform float dense, cell; out vec4 color;
      void main() { vec2 p = vec2(gl_FragCoord.x, size.y * dense - gl_FragCoord.y) / dense;
        color = cell < 1.5 ? texture(texPage, p / size) : textureLod(texPage, min((floor(p / cell) + .5) * cell / size, 1. - .5 * cell / size), log2(cell * dense)); }`);
    picture(gl, 0, whole, true);
    const blocks = gl.createVertexArray(), none = gl.createVertexArray();
    gl.bindVertexArray(blocks);
    const fill = numbers(gl, [4, 4], true);
    const steps = [1, cell / 8, cell / 4, cell / 2, cell], tilt = [0, 0], LAND = cell * 0.55;
    let time = 0, left = 0, was = false, shown = false;

    function blast(bx, by) {
      const R = Math.min(W, H) * 0.115;
      for (let j = Math.max(0, Math.floor((by - R) / cell)); j <= Math.min(tall - 1, (by + R) / cell); j++) for (let i = Math.max(0, Math.floor((bx - R) / cell)); i <= Math.min(wide - 1, (bx + R) / cell); i++) {
        const k = j * wide + i, x = (i + 0.5) * cell, y = (j + 0.5) * cell, d = Math.hypot(x - bx, y - by) / R, deep = (1 - d * d) * cell * 5;
        if (d > 1 || deep <= dug[k]) continue;
        const again = dug[k] > 0;
        dug[k] = deep;
        if (again && Math.random() < 0.6) continue;
        for (let c = 0; c < 2 && bits.length < 5500; c++) {
          const force = (1.2 - d) * 700 * (0.5 + Math.random());
          bits.push({ x, y, z: height[k] * (0.4 + 0.6 * c), hx: x, hy: y, vx: (x - bx) / R * force + (Math.random() - 0.5) * 160, vy: (y - by) / R * force - 260 * Math.random() - 160, vz: 260 + 520 * Math.random(),
            size: cell * (0.5 + 0.22 * Math.random()), spin: 0, turn: (Math.random() - 0.5) * 14, k, rest: false, wait: 0 });
        }
      }
    }
    function fall(b, h) {
      if (b.rest) return;
      b.vy += 2300 * h; b.vz -= 1500 * h;
      b.x += b.vx * h; b.y += b.vy * h; b.z += b.vz * h; b.spin += b.turn * h;
      if (b.z < cell * 2) { b.z = cell * 2; b.vz = Math.abs(b.vz) * 0.3; }
      if (b.x < cell / 2) { b.x = cell / 2; b.vx = Math.abs(b.vx) * 0.5; } if (b.x > W - cell / 2) { b.x = W - cell / 2; b.vx = -Math.abs(b.vx) * 0.5; }
      let c = Math.round(b.x / LAND);
      if (b.y < ground - heap[c] - b.size / 2) return;
      if (b.vy > 420) { b.y = ground - heap[c] - b.size / 2; b.vy *= -0.32; b.vx = b.vx * 0.6 + (Math.random() - 0.5) * 120; b.turn *= -0.5; return; }
      for (let go = 0; go < 14; go++) {   // roll down to where it's lower
        const l = c > 0 ? heap[c - 1] : Infinity, r = c < heap.length - 1 ? heap[c + 1] : Infinity;
        if (Math.min(l, r) < heap[c] - LAND * 1.1) c += l < r || l === r && go % 2 ? -1 : 1; else break;
      }
      b.x = Math.min(W - cell / 2, Math.max(cell / 2, c * LAND)); b.y = ground - heap[c] - b.size / 2; heap[c] += b.size * 0.78;
      b.spin = (Math.random() - 0.5) * 0.7; b.z = cell * (1.6 + Math.random() * 1.8); b.rest = true;
    }
    return { takes: 1.5, bits, heap, frame(passed, pointer, lean) {
      time += passed;
      const back = ease(0.05, 0.6, left), stage = left ? Math.ceil(4 * (1 - ease(0.6, 1, left))) : Math.min(4, Math.floor(time / 0.2)), up = 1 - back;
      const flat = !left && time < 0.95 || left > 0.6;
      if (!left) {
        if (time > 1.9 && pointer.down && (!was || Math.hypot(pointer.x - was.x, pointer.y - was.y) > cell * 5)) { blast(pointer.x, pointer.y); was = { x: pointer.x, y: pointer.y }; }
        if (!pointer.down) was = false;
        if (time > 2.2 && !shown) { shown = true; if (!bits.length) blast(W * 0.5, H * 0.52); }   // one by itself, to show what a click does
      }
      if (flat) {
        gl.bindVertexArray(none); gl.disable(gl.DEPTH_TEST);
        coarse.set({ texPage: 0, size: [W, H], dense, cell: steps[Math.max(0, stage)] });
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        return;
      }
      const mx = pointer.inside ? pointer.x / W - 0.5 : 0, my = pointer.inside ? pointer.y / H - 0.5 : 0, k = Math.min(1, passed * 4), stand = ease(0.95, 2, time) * up;
      tilt[0] += ((mx * 0.55 + lean * 0.25) * stand - tilt[0]) * k; tilt[1] += ((-my * 0.4 - 0.16) * stand - tilt[1]) * k;
      if (left) { tilt[0] *= 1 - back; tilt[1] *= 1 - back; }
      for (let i = 0; i < n; i++) {
        const x = (i % wide + 0.5) * cell, y = (Math.floor(i / wide) + 0.5) * cell, rise = ease(0, 1, (time - 0.95 - Math.hypot(x - W / 2, y - H / 2) / Math.hypot(W, H) * 0.9) / 0.7);
        let to = tallness[i] * rise;
        if (pointer.inside && !left) { const d = ((x - pointer.x) ** 2 + (y - pointer.y) ** 2) / 3600; if (d < 4) to *= 1 - 0.75 * Math.exp(-d * 1.4); }
        if (dug[i]) to = -dug[i];
        height[i] += (to - height[i]) * Math.min(1, passed * (dug[i] ? 26 : 13));
      }
      for (let i = 0; i < n; i++) {   // sunlight from the top left
        let dark = 0;
        for (let s = 1; s < 5; s++) { const j = i - s * (wide + 1); if (j < 0 || j % wide > i % wide) break; dark = Math.max(dark, (height[j] - height[i]) / cell - s * 0.75); }
        shade[i] = (1 - 0.42 * Math.min(1, Math.max(0, dark)) * stand) * (dug[i] ? 1 - 0.42 * up * Math.min(1, -height[i] / (cell * 4)) : 1);
      }
      let count = 0;
      for (let i = 0; i < n; i++) out.set([(i % wide + 0.5) * cell, (Math.floor(i / wide) + 0.5) * cell, -cell * 9 * Math.max(0.05, stand), height[i] * up, cell, 0, shade[i], i], count++ * 8);
      for (const b of bits) {
        if (!left) for (let s = 0; s < 2; s++) fall(b, passed / 2);
        const m = (a, z) => a + (z - a) * back, z = m(b.z, 0);
        out.set([m(b.x, b.hx), m(b.y, b.hy), z - b.size / 2, z + b.size / 2, m(b.size, cell), b.spin * (1 - back), 1, b.k], count++ * 8);
      }
      gl.bindVertexArray(blocks); fill(out, count); gl.enable(gl.DEPTH_TEST);
      const [r, gr, b] = page.paper; gl.clearColor(r * 0.84, gr * 0.82, b * 0.8, 1); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      block.set({ texPage: 0, size: [W, H], tilt, cell, dense, wide });
      gl.drawArraysInstanced(gl.TRIANGLES, 0, 36, count);
    }, leave(done) { left = Math.max(1e-3, done); } };
  }

  return [null, hole, melt, paper, pixels];
})();
