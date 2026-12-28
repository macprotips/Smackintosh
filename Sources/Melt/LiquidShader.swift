let liquidShader = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float2 size, grid, gravity, spare, pointer, pointerSpeed;
    float4 notch;
    float cell, dt, time, landing;
    float loose, dense, restoring, stopped;
    float press, kick, scale, passed;
    float last, pieces;
    float2 spare4;
};
// The grid sums whole numbers. Mass needs a finer scale, as rounding it down speeds the liquid up.
constant float PAD = 3.0, FIXED = 131072.0, FINE = 8388608.0, DRAIN = 2.2, HOME = 2.8;
constant float BULK = 60.0, COHERE = 100.0, TENSION = 2600.0;
constexpr sampler smooth_(filter::linear, mip_filter::linear, address::clamp_to_edge);

static float hash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}
static float2 uvOf(float2 p, constant U &u) { return float2(p.x, u.size.y - p.y) / u.size; }
/// When a place melts, with drips running ahead, most of all along window edges.
static float melts(float2 p, constant U &u, texture2d<float> when) {
    float2 t = when.sample(smooth_, uvOf(p, u), level(0.0)).rg;
    return u.landing + t.r + t.g * noise(float2(p.x / 34.0, p.y / 700.0)) + 0.03 * noise(p / 40.0);
}
/// Half the width of the drain in the middle of the floor.
static float mouth(constant U &u) { return u.restoring < 0.0 ? -1.0 : u.size.x * (0.024 * smoothstep(0.1, 0.6, u.restoring) + 0.03 * smoothstep(1.8, 2.15, u.restoring)); }
static bool opened(float x, constant U &u) { return abs(x - u.size.x * 0.5) < mouth(u); }
/// Seconds since a drop turned liquid; negative before. `home`: place, melting time, drip strength.
static float ageOf(float4 home, constant U &u) { return home.z > u.stopped ? -1.0 : u.time - home.z; }
/// Words lose their shape at once, or their strokes would smear.
static bool isWords(float drip) { return drip < 0.02; }
/// Area of a drop in square points.
static float volume(float age, constant U &u) {
    // While it drains every drop shrinks, so the level sinks evenly.
    float left = u.restoring > 0.0 ? 1.0 - 0.96 * smoothstep(-0.1, DRAIN + 0.05, u.restoring) : 1.0;
    return mix(u.loose * u.loose, u.dense * u.dense, smoothstep(0.1, 1.5, age)) * left;
}
/// An icon that falls in whole. `gone`: share dissolved; `wet`: how far it's under.
struct Piece { float2 middle, half_; float start, docked; };
struct Adrift { float2 at, v; float angle, spin, age, gone, seed, wet, spare, spare2; };
/// Whether a drop is still part of a piece.
static bool held(float4 home, uint i, const device Adrift *drift) {
    return home.w >= 1.0 && drift[uint(home.w) - 1].gone < 0.15 + 0.7 * hash(float2(i % 977, i / 977));
}
kernel void plan(constant U &u [[buffer(0)]], device float4 *home [[buffer(3)]], const device Piece *piece [[buffer(7)]],
                 texture2d<float> when [[texture(0)]], uint i [[thread_position_in_grid]]) {
    if (home[i].w >= 1.0) { home[i].z = piece[uint(home[i].w) - 1].start; return; }
    home[i].zw = float2(melts(home[i].xy, u, when), when.sample(smooth_, uvOf(home[i].xy, u), level(0.0)).g);
}

// MARK: The fluid

struct Near { int2 base; float2 w[3]; float2 off; };
static Near nearTo(float2 x) {   // the 3 by 3 cells around a drop, and their weights
    Near n;
    n.base = int2(x - 0.5);
    float2 f = x - float2(n.base);
    n.w[0] = 0.5 * (1.5 - f) * (1.5 - f);
    n.w[1] = 0.75 - (f - 1.0) * (f - 1.0);
    n.w[2] = 0.5 * (f - 0.5) * (f - 0.5);
    n.off = f;
    return n;
}

kernel void wipe(device float4 *sums [[buffer(5)]], uint i [[thread_position_in_grid]]) { sums[i] = 0.0; }

#define DROPS constant U &u [[buffer(0)]], device float4 *place [[buffer(1)]], device float4 *motion [[buffer(2)]], \\
    const device float4 *home [[buffer(3)]], device float *density [[buffer(4)]], \\
    const device Piece *piece [[buffer(7)]], const device Adrift *drift [[buffer(8)]]

kernel void scatter(DROPS, device atomic_int *sums [[buffer(5)]], uint i [[thread_position_in_grid]]) {
    float age = ageOf(home[i], u);
    if (age < 0.0 || place[i].y < -14.0 || held(home[i], i, drift)) return;   // or it has drained
    float2 x = place[i].xy / u.cell + PAD, v = place[i].zw / u.cell;
    float m = volume(age, u) / (u.cell * u.cell);
    float2x2 c = float2x2(motion[i].xy, motion[i].zw);
    // Thick at first, then watery.
    v += u.gravity / u.cell * smoothstep(0.0, 0.2, age) * u.dt;
    if (u.restoring > 0.0) {   // along the floor to the drain
        float pull = (u.size.x * 0.5 - place[i].x) / 1352.0 * mix(500.0, 15000.0, smoothstep(1.45, 2.0, u.restoring));
        v.x += pull / u.cell * smoothstep(150.0, 0.0, place[i].y) * smoothstep(0.0, 0.4, u.restoring) * u.dt;
    }
    // Resists squeezing strongly and stretching slightly, which forms drops and strings.
    float full = density[i], r = min(full, 1.6), pressure = r > 1.0 ? 52000.0 * (r * r * r - 1.0) : -COHERE * mix(3.0, 1.0, smoothstep(0.6, 1.3, age)) * (1.0 - r) * smoothstep(0.15, 0.6, r);
    // Pressure eases in, or the melting edge froths. Windows hold together less, so they thin instead of tearing.
    pressure *= r > 1.0 ? mix(0.08, 1.0, smoothstep(0.1, 0.8, age)) : mix(1.0, 0.22 + 0.78 * smoothstep(0.7, 1.4, age), home[i].w < 1.0 ? smoothstep(0.38, 0.48, home[i].w) : 0.0);
    float2x2 stress = 2.6 * (c + transpose(c));
    pressure -= BULK * (c[0][0] + c[1][1]) * min(full, 1.0);      // swallows sound, which would keep it simmering
    stress[0][0] -= pressure;
    stress[1][1] -= pressure;
    float2x2 push = m * c - (u.dt * 4.0 * m / max(full, 0.05)) * stress;
    Near n = nearTo(x);
    for (int a = 0; a < 3; a++) for (int b = 0; b < 3; b++) {
        int2 g = n.base + int2(a, b);
        float w = n.w[a].x * n.w[b].y;
        float2 p = w * (m * v + push * (float2(a, b) - n.off));
        int k = (g.y * int(u.grid.x) + g.x) * 4;
        atomic_fetch_add_explicit(&sums[k], int(rint(w * m * FINE)), memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[k + 1], int(rint(p.x * FIXED)), memory_order_relaxed);
        atomic_fetch_add_explicit(&sums[k + 2], int(rint(p.y * FIXED)), memory_order_relaxed);
    }
}

/// How full a cell is. Beyond the walls it's as full as beside them, so the liquid meets them squarely. Not beyond the
/// top unless it's pulled there, or surface tension would hold drops up against gravity.
static float filled(int2 g, constant U &u, const device int4 *sums) {
    g = clamp(g, int2(PAD), int2(PAD + u.size / u.cell) + int2(0, u.gravity.y < 0.0 ? 3 : 0));
    return min(float(sums[g.y * int(u.grid.x) + g.x].x) / FINE, 1.0);
}
/// Which way the liquid thickens, over 3 by 3 cells.
static float2 inward(int2 g, constant U &u, const device int4 *sums) {
    float a = filled(g + int2(-1, -1), u, sums), b = filled(g + int2(0, -1), u, sums), c = filled(g + int2(1, -1), u, sums), d = filled(g + int2(-1, 0), u, sums);
    float e = filled(g + int2(1, 0), u, sums), f = filled(g + int2(-1, 1), u, sums), h = filled(g + int2(0, 1), u, sums), k = filled(g + int2(1, 1), u, sums);
    return float2(c + 2.0 * e + k - a - 2.0 * d - f, f + 2.0 * h + k - a - 2.0 * b - c) / 8.0;
}

kernel void solve(constant U &u [[buffer(0)]], const device int4 *sums [[buffer(5)]], device float4 *grid [[buffer(6)]],
                  const device Piece *piece [[buffer(7)]], const device Adrift *drift [[buffer(8)]], uint i [[thread_position_in_grid]]) {
    float4 s = float4(sums[i]) / float4(FINE, FIXED, FIXED, 1.0);
    if (s.x < 1e-4) { grid[i] = 0.0; return; }
    float2 v = s.yz / s.x, g = float2(i % uint(u.grid.x), i / uint(u.grid.x)), p = (g - PAD) * u.cell;

    // Surface tension: curved surfaces pull themselves straight, and thin necks snap into drops.
    int2 at = int2(g);
    float2 slope = inward(at, u, sums);
    if (dot(slope, slope) > 1e-3) {
        float2 e = inward(at + int2(1, 0), u, sums), w = inward(at - int2(1, 0), u, sums), n = inward(at + int2(0, 1), u, sums), f = inward(at - int2(0, 1), u, sums);
        float bend = -0.5 * (e.x / max(length(e), 0.03) - w.x / max(length(w), 0.03) + n.y / max(length(n), 0.03) - f.y / max(length(f), 0.03));
        v += slope * clamp(bend, -1.0, 1.0) * TENSION / max(s.x, 0.25) * u.dt;
    }

    float2 away = p - u.pointer;
    float d = length(away);
    if (d < 130.0) {
        if (u.press > 0.0) {   // pressed: gathers liquid
            float2 want = (u.pointerSpeed * 0.9 - away * 9.0) / u.cell;
            v = mix(v, want, smoothstep(130.0, 40.0, d) * min(1.0, 26.0 * u.dt));
        } else {               // moving: drags some along
            v = mix(v, u.pointerSpeed / u.cell, smoothstep(58.0, 12.0, d) * min(1.0, 30.0 * u.dt) * smoothstep(20.0, 200.0, length(u.pointerSpeed)));
        }
    }
    // Falling pieces push the liquid aside and drag some along.
    for (int k = 0; k < int(u.pieces) && u.restoring < 0.0; k++) {
        Adrift d = drift[k];
        float2 q = (p - d.at) / (piece[k].half_ + u.cell);
        float l = length(q);
        if (d.age <= 0.0 || l > 1.0) continue;
        float2 out = q / max(l, 0.05) * length(d.v) * 0.5;
        v = mix(v, (d.v + out) / u.cell, smoothstep(1.0, 0.5, l) * (1.0 - d.gone) * smoothstep(180.0, 600.0, length(d.v - v * u.cell)) * min(1.0, 22.0 * u.dt));
    }
    if (u.kick > 0.0) {
        float2 up = -u.gravity / max(length(u.gravity), 300.0);
        v += (up * (0.55 + 0.9 * noise(p / 80.0 + u.time)) + 0.5 * float2(up.y, -up.x) * (noise(p / 60.0 - u.time) - 0.5)) * u.kick / u.cell;
    }
    // Walls and the camera housing; liquid slides along them.
    float2 low = float2(PAD), high = PAD + u.size / u.cell;
    if (u.restoring > 1.2) v.y = min(v.y, 0.0);   // the last of it meets over the drain without splashing
    if (g.x <= low.x) v.x = max(v.x, 0.0);
    if (g.y <= low.y && !opened(p.x, u)) v.y = max(v.y, 0.0);
    if (g.x >= high.x) v.x = min(v.x, 0.0);
    if (g.y >= high.y) v.y = min(v.y, 0.0);
    if (u.notch.z > 0.0 && p.x > u.notch.x && p.x < u.notch.x + u.notch.z && p.y > u.notch.y) {
        float l = p.x - u.notch.x, r = u.notch.x + u.notch.z - p.x, b = p.y - u.notch.y;
        if (b < min(l, r)) v.y = min(v.y, 0.0); else if (l < r) v.x = min(v.x, 0.0); else v.x = max(v.x, 0.0);
    }
    float fast = length(v), limit = 0.4 / u.dt;
    grid[i] = float4(fast > limit ? v * limit / fast : v, s.x, 0.0);
}

kernel void gather(DROPS, const device float4 *grid [[buffer(6)]], uint i [[thread_position_in_grid]]) {
    float age = ageOf(home[i], u);
    if (age < 0.0 || place[i].y < -14.0) return;
    if (held(home[i], i, drift)) {
        uint k = uint(home[i].w) - 1;
        float2 q = home[i].xy - piece[k].middle;
        float co = cos(drift[k].angle), si = sin(drift[k].angle);
        place[i] = float4(clamp(drift[k].at + float2(q.x * co - q.y * si, q.x * si + q.y * co), float2(0.6, u.restoring < 0.0 ? 0.6 : -900.0), u.size - 0.6), drift[k].v);
        motion[i] = 0.0;
        density[i] = 1.0;
        return;
    }
    float2 x = place[i].xy / u.cell + PAD, v = 0.0;
    float2x2 c = float2x2(0.0);
    float full = 0.0;
    Near n = nearTo(x);
    for (int a = 0; a < 3; a++) for (int b = 0; b < 3; b++) {
        float4 g = grid[(n.base.y + b) * int(u.grid.x) + n.base.x + a];
        float w = n.w[a].x * n.w[b].y;
        float2 q = w * g.xy, d = float2(a, b) - n.off;
        v += q;
        full += w * g.z;
        c += float2x2(q * d.x, q * d.y);
    }
    // Slow currents die down sooner, or it would never come to rest.
    v *= exp(-u.dt * (0.4 + 2.0 * smoothstep(170.0, 20.0, length(v) * u.cell) * smoothstep(0.6, 0.9, full) + 7.0 * (1.0 - smoothstep(0.05, 0.4, age))));
    float2 to = place[i].xy + v * u.cell * u.dt;
    place[i] = float4(clamp(to, float2(0.6, place[i].y < 0.5 || opened(to.x, u) ? -15.0 : 0.6), u.size - 0.6), v * u.cell);
    motion[i] = float4(c[0], c[1]) * 4.0;
    density[i] = full * (1.0 - u.dt * 4.0 * (c[0][0] + c[1][1]));   // at its new place
}

// MARK: Ink

/// What stands out in the picture becomes ink; plain backgrounds turn into nearly clear liquid.
kernel void inkOut(texture2d<float> cut [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 at [[thread_position_in_grid]]) {
    float2 uv = (float2(at) + 0.5) / float2(out.get_width(), out.get_height());
    float4 c = cut.sample(smooth_, uv, level(0.0)), around = cut.sample(smooth_, uv, level(6.5));
    float3 own = c.rgb / max(c.a, 1e-3), usual = around.rgb / max(around.a, 1e-3);
    float vivid = max(own.r, max(own.g, own.b)) - min(own.r, min(own.g, own.b));
    float a = c.a * max(0.07, max(smoothstep(0.08, 0.34, distance(own, usual)), 0.95 * smoothstep(0.24, 0.55, vivid)));
    out.write(float4(own * a, a), at);
}

/// The liquid's speed, smoothed: grid noise would fray the ink.
kernel void even(constant U &u [[buffer(0)]], device float4 *out [[buffer(5)]], const device float4 *grid [[buffer(6)]], uint i [[thread_position_in_grid]]) {
    int2 size = int2(u.grid), at = int2(i % uint(size.x), i / uint(size.x));
    float3 s = 0.0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
        int2 g = clamp(at + int2(x, y), 0, size - 1);
        float4 v = grid[g.y * size.x + g.x];
        float w = exp(-float(x * x + y * y) / 2.6) * min(v.z, 1.0);
        s += float3(v.xy * w, w);
    }
    out[i] = float4(s.z > 1e-5 ? s.xy / s.z : 0.0, grid[i].z, 0.0);
}

/// Speed at a place, in points; z is 0 where there's no liquid.
static float3 speedAt(float2 p, constant U &u, const device float4 *grid) {
    Near n = nearTo(clamp(p, 0.0, u.size) / u.cell + PAD);
    float3 s = 0.0;
    for (int a = 0; a < 3; a++) for (int b = 0; b < 3; b++) {
        float4 g = grid[(n.base.y + b) * int(u.grid.x) + n.base.x + a];
        float w = n.w[a].x * n.w[b].y * step(1e-4, g.z);
        s += float3(g.xy * w, w);
    }
    return s.z > 1e-3 ? float3(s.xy / s.z * u.cell, 1.0) : 0.0;
}
/// Bicubic lookup, which keeps fine threads of ink sharp.
static float4 sharp(texture2d<float> t, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height()), x = uv * size - 0.5, i = floor(x), f = x - i;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f), w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w = w1 + w2, a = (i - 0.5) / size, m = (i + 0.5 + w2 / w) / size, b = (i + 2.5) / size;
    float4 mid = t.sample(smooth_, m, level(0.0));
    float4 sum = mid * w.x * w.y + t.sample(smooth_, float2(a.x, m.y), level(0.0)) * w0.x * w.y + t.sample(smooth_, float2(b.x, m.y), level(0.0)) * w3.x * w.y
        + t.sample(smooth_, float2(m.x, a.y), level(0.0)) * w.x * w0.y + t.sample(smooth_, float2(m.x, b.y), level(0.0)) * w.x * w3.y;
    sum /= w.x * w.y + (w0.x + w3.x) * w.y + w.x * (w0.y + w3.y);
    return clamp(sum, 0.0, 1.0);
}
/// Moves the ink with the liquid.
kernel void flow(constant U &u [[buffer(0)]], const device float4 *grid [[buffer(5)]], texture2d<float> from [[texture(0)]], texture2d<float> ink [[texture(1)]],
                 texture2d<float, access::write> to [[texture(2)]], texture2d<float> when [[texture(3)]], uint2 at [[thread_position_in_grid]]) {
    float2 uv = (float2(at) + 0.5) / float2(to.get_width(), to.get_height()), p = float2(uv.x, 1.0 - uv.y) * u.size;
    float since = u.time - melts(p, u, when), drip = when.sample(smooth_, uv, level(0.0)).g;
    float4 fresh = ink.sample(smooth_, uv, level(isWords(drip) ? 4.0 : 0.4));
    if (since > -0.15 && since < (drip < 0.1 ? 0.06 : 0.12) && fresh.a > 0.03) { to.write(fresh, at); return; }
    float3 v = speedAt(p, u, grid);
    if (v.z == 0.0) { to.write(from.sample(smooth_, uv, level(0.0)) * 0.9, at); return; }
    v = speedAt(p - v.xy * u.passed * 0.5, u, grid);
    to.write(sharp(from, uvOf(p - v.xy * u.passed, u)) * exp(-0.012 * u.passed), at);
}

/// Pieces fall, bob, drift and right themselves, and dissolve as they move through the liquid.
kernel void float_(constant U &u [[buffer(0)]], const device float4 *grid [[buffer(6)]], const device Piece *piece [[buffer(7)]],
                   device Adrift *drift [[buffer(8)]], uint i [[thread_position_in_grid]]) {
    Piece k = piece[i];
    Adrift d = drift[i];
    d.age = u.time - k.start;
    if (d.age <= 0.0 || k.start > u.stopped) return;
    const int steps = 4;
    float dt = min(u.passed, d.age) / float(steps), going = 0.0;
    float2 room = min(k.half_ * 0.85, u.size * 0.4);
    if (u.kick > 0.0) d.v -= u.gravity / max(length(u.gravity), 300.0) * u.kick;
    for (int step_ = 0; step_ < steps; step_++) {
        float2 flow = 0.0, across = 0.0, dry = 0.0;
        float under = 0.0, full = 0.0;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {   // how far it's under, and the flow around it
            float2 off = float2(x, y) * k.half_ * 0.7, g = clamp((d.at + off) / u.cell + PAD, PAD + 1.0, u.grid - PAD - 2.0);
            float4 c = grid[int(g.y + 0.5) * int(u.grid.x) + int(g.x + 0.5)];
            float m = saturate(c.z);
            under += m / 9.0;
            flow += c.xy * u.cell * m;
            across += float2(off.x * c.y - off.y * c.x, dot(off, off)) * u.cell * m;
            full += m;
            dry -= float2(x, y) * m;
        }
        flow /= max(full, 1e-3);
        d.wet = under;
        // Buoyancy at right angles to the surface. It fades as the piece softens and sinks.
        float heavy = length(u.gravity), lift = mix(1.4 + 0.25 * hash(float2(i, 2.3)), 0.93, smoothstep(0.12, 0.5, d.gone));
        float2 rise = -u.gravity / max(heavy, 1.0);
        if (length(dry) > 0.5) rise = normalize(rise + 0.8 * normalize(dry));
        d.v += (u.gravity + rise * heavy * lift * under) * dt;
        d.v = mix(d.v, flow, 1.0 - exp(-7.0 * under * dt));
        float2 away = d.at - u.pointer;   // the pointer moves it like the liquid
        if (length(away) < 100.0) {
            float2 to = u.press > 0.0 ? u.pointerSpeed * 0.9 - away * 9.0 : u.pointerSpeed;
            float hold = u.press > 0.0 ? 1.0 : smoothstep(20.0, 200.0, length(u.pointerSpeed));
            d.v = mix(d.v, to, smoothstep(100.0, 30.0, length(away)) * min(1.0, 12.0 * dt) * hold);
        }
        float up = atan2(u.gravity.x, max(-u.gravity.y, 1.0)), lean = sin(d.angle - up);
        d.spin += (clamp(across.x / max(across.y / u.cell, 1.0) / u.cell, -5.0, 5.0) * 6.0 - 16.0 * lean - 5.0 * d.spin) * under * dt;
        d.angle += d.spin * dt;
        d.at += d.v * dt;
        going += length(d.v) * dt * under;
        float2 to = clamp(d.at, float2(room.x, d.at.y < room.y - 1.0 || opened(d.at.x, u) ? -400.0 : room.y), u.size - room);
        if (to.x != d.at.x) d.v.x *= -0.3;
        if (to.y != d.at.y) { d.v.y *= -0.25; d.v.x *= 0.8; d.spin = d.spin * 0.5 - 3.0 * sin(d.angle * 2.0) * 0.2; }
        d.at = to;
    }
    for (int j = 0; j < int(u.pieces); j++) {   // pieces push each other aside
        float2 away = d.at - drift[j].at;
        float near = length(away), reach = 0.95 * (min(k.half_.x, k.half_.y) + min(piece[j].half_.x, piece[j].half_.y)) * (1.0 - max(d.gone, drift[j].gone));
        if (j != int(i) && drift[j].age > 0.0 && near > 0.1 && near < reach) {
            float into = dot(d.v - drift[j].v, away / near);
            d.at += away / near * (reach - near) * min(0.5, 16.0 * u.passed);
            d.v -= away / near * min(into, 0.0) * 0.5;
        }
    }
    if (u.restoring > 0.0) {   // they circle the drain and come apart
        d.v.x += clamp((u.size.x * 0.5 - d.at.x) * 8.0, -2200.0, 2200.0) * u.passed;
        d.spin += 14.0 * u.passed;
        d.gone += 0.6 * u.passed * smoothstep(0.2, 0.8, u.restoring);
    }
    d.gone = min(1.0, d.gone + going / (2300.0 + 2000.0 * hash(float2(i, 6.1))) + d.wet * u.passed / 45.0);
    drift[i] = d;
}

struct Stamp { float4 at [[position]]; float2 uv, local, half_; float rate, gone, seed, docked; };
vertex Stamp stampVertex(uint v [[vertex_id]], uint i [[instance_id]], constant U &u [[buffer(0)]], const device Piece *piece [[buffer(1)]],
                         const device Adrift *drift [[buffer(2)]]) {
    Stamp o;
    Adrift d = drift[i];
    o.local = float2(v & 1, v >> 1) * 2.0 - 1.0;
    float2 q = o.local * piece[i].half_;
    o.uv = uvOf(piece[i].middle + q, u);
    o.at = float4((d.at + float2(q.x * cos(d.angle) - q.y * sin(d.angle), q.x * sin(d.angle) + q.y * cos(d.angle))) / u.size * 2.0 - 1.0, 0.0, 1.0);
    if (piece[i].start > min(u.time, u.stopped)) o.at = float4(-2, -2, 0, 1);
    o.half_ = piece[i].half_;
    o.docked = piece[i].docked;
    o.gone = d.gone;
    o.seed = d.seed;
    // A soft piece is carried apart by the liquid.
    o.rate = d.wet * (1.0 - exp(-u.passed * mix(0.5, 9.0, smoothstep(0.1, 0.6, d.gone))));
    return o;
}
static float4 pieceAt(Stamp in, texture2d<float> cut, texture2d<float> tray, float2 size) {
    // It loses its shape and wears away from the edges in.
    float2 at = in.local * in.half_, run = float2(noise(at / 13.0 + in.seed), noise(at / 13.0 + in.seed + 31.0)) - 0.5;
    float2 uv = in.uv + run * 34.0 * in.gone * in.gone / size;
    float4 c = in.docked > 0.0 ? tray.sample(smooth_, uv, level(3.0 * in.gone)) : cut.sample(smooth_, uv, level(3.0 * in.gone));
    float2 q = in.local * in.local;
    float left = 0.7 * (1.0 - pow(dot(q, q), 0.25)) + 0.22 * noise(at / 13.0 + in.seed) + 0.08 * noise(at / 5.0 - in.seed);
    return c * (in.gone > 0.0 ? smoothstep(in.gone * 1.2 - 0.2, in.gone * 1.2 - 0.06, left) : 1.0);
}
fragment float4 stampFragment(Stamp in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> cut [[texture(0)]],
                             texture2d<float> tray [[texture(1)]]) {
    return pieceAt(in, cut, tray, u.size) * in.rate;
}
fragment float4 wholeFragment(Stamp in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> cut [[texture(0)]],
                             texture2d<float> tray [[texture(1)]]) {
    return pieceAt(in, cut, tray, u.size);
}

// MARK: Drawing

/// A small mask of the liquid, blurred to give the distance from its edge.
kernel void outline(texture2d<float> amounts [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                    texture2d<float> others [[texture(2)]], uint2 at [[thread_position_in_grid]]) {
    float2 uv = (float2(at) + 0.5) / float2(out.get_width(), out.get_height()), a = amounts.sample(smooth_, uv).rg + others.sample(smooth_, uv).rg;
    float body = smoothstep(0.22, 0.5, a.x);
    out.write(float4(body, body * saturate(a.y / max(a.x, 1e-3)), 0, 0), at);
}

kernel void shrink(texture2d<float> amounts [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                    texture2d<float> others [[texture(2)]], uint2 at [[thread_position_in_grid]]) {
    float2 uv = (float2(at) + 0.5) / float2(out.get_width(), out.get_height());
    out.write(amounts.sample(smooth_, uv) + others.sample(smooth_, uv), at);
}

struct Drop { float4 at [[position]]; float2 local; float2 home; float radius; float weight; float level; float wet; };

vertex Drop dropVertex(uint v [[vertex_id]], uint i [[instance_id]], constant U &u [[buffer(0)]], const device float4 *place [[buffer(1)]],
                       const device float4 *motion [[buffer(2)]], const device float4 *home [[buffer(3)]], const device float *density [[buffer(4)]],
                       constant bool &crisp [[buffer(5)]], const device Adrift *drift [[buffer(8)]]) {
    Drop o;
    float at = home[i].z, age = u.time - at;
    // Drawn just before it lets go, so the picture underneath can be removed unseen.
    if (age < -0.1 || at > u.stopped || (age < 1.1) != crisp || held(home[i], i, drift)) {   // held: the piece is drawn instead
        o.at = float4(-2, -2, 0, 1); o.radius = 1; return o; }
    float vol = volume(age, u), full = age < 0.02 ? 1.0 : density[i];
    float wide = max(u.loose, u.dense);
    // Single drops are small and round; together they form one smooth body.
    float r = mix(mix(4.6, 2.45 * mix(wide, u.dense, 0.75 * smoothstep(0.6, 2.2, age)), smoothstep(0.12, 0.5, full)), 2.3 * u.loose, 1.0 - smoothstep(0.0, 0.5, age));
    float share = min(vol / max(full, 0.02), 3.3 * r * r / M_PI_F);
    if (age < 0.02) share = u.loose * u.loose;
    // Hides most fine spray, which looks like sand.
    float alone = 1.0 - smoothstep(0.07, 0.2, full);
    if (age > 0.3) share *= mix(1.0, step(hash(float2(i, 5.7)), 0.25), alone);
    share *= 1.0 + 0.12 * smoothstep(0.4, 0.9, full);
    o.weight = share * 3.0 / (M_PI_F * r * r);
    float2 corner = float2(v & 1, v >> 1) * 2.0 - 1.0, p = place[i].xy + corner * r;
    o.at = float4(p / u.size * 2.0 - 1.0, 0.0, 1.0);
    o.local = corner;
    o.home = home[i].xy;
    o.radius = r;
    // The picture on a drop blurs as it melts, down to its colour.
    bool words = home[i].w < 1.0 && isWords(home[i].w);
    o.level = 5.0 * (words ? smoothstep(0.0, 0.16, age) : smoothstep(0.1, 1.9, age));
    o.wet = smoothstep(0.05, words ? 0.5 : 1.3, age);
    return o;
}

struct Sums { float4 color [[color(0)]]; float2 amount [[color(1)]]; };

fragment Sums dropFragment(Drop in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> cut [[texture(0)]]) {
    float d = 1.0 - dot(in.local, in.local);
    if (d <= 0.0) discard_fragment();
    float w = d * d * in.weight;
    float2 uv = uvOf(in.home + in.local * in.radius, u);
    float4 c = cut.sample(smooth_, uv, level(in.level));
    Sums o;
    o.color = c * w;
    o.amount = float2(w, w * in.wet);
    return o;
}

struct Screen { float4 at [[position]]; float2 uv; float level [[flat]]; };
vertex Screen screenVertex(uint v [[vertex_id]], constant U &u [[buffer(0)]], texture2d<float> soft [[texture(0)]]) {
    Screen o;
    // How high the liquid stands around the drain.
    o.level = 0.0;
    if (u.restoring > 0.0) {
        for (int x = 0; x < 6; x++) for (int y = 0; y < 48; y++)
            o.level += soft.sample(smooth_, float2(0.5 + (x < 3 ? -1.0 : 1.0) * (0.06 + 0.03 * float(x % 3)), 1.0 - (float(y) + 0.5) / 96.0), level(0.0)).r;
        o.level *= u.size.y / 96.0 / 6.0;
    }
    o.uv = float2((v << 1) & 2, v & 2);
    o.at = float4(o.uv.x * 2.0 - 1.0, 1.0 - o.uv.y * 2.0, 0.0, 1.0);
    return o;
}

/// Caustics: the net of light on the floor of a pool.
static float caustics(float2 at, float time) {
    float2 p = fract(at) * 2.0 * M_PI_F - 250.0, i = p;
    float c = 1.0;
    for (int n = 1; n <= 4; n++) {
        float t = time * (1.0 - 3.5 / float(n));
        i = p + float2(cos(t - i.x) + sin(t + i.y), sin(t - i.y) + cos(t + i.x));
        c += 1.0 / length(p * 0.005 / float2(sin(i.x + t), cos(i.y + t)));
    }
    return saturate(pow(abs(1.17 - pow(c / 4.0, 1.4)), 8.0));
}

/// What's behind the liquid: wallpaper, and things that haven't melted.
static float3 behind(float2 uv, constant U &u, texture2d<float> picture, texture2d<float> wallpaper, texture2d<float> when) {
    float at = melts(float2(uv.x, 1.0 - uv.y) * u.size, u, when);
    return u.time > at && at <= u.stopped ? wallpaper.sample(smooth_, uv).rgb : picture.sample(smooth_, uv).rgb;
}

fragment float4 screenFragment(Screen in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> picture [[texture(0)]], texture2d<float> after [[texture(1)]],
                               texture2d<float> wallpaper [[texture(2)]], texture2d<float> cut [[texture(3)]],
                               texture2d<float> colors [[texture(4)]], texture2d<float> amounts [[texture(5)]], texture2d<float> soft [[texture(6)]],
                               texture2d<float> wide [[texture(7)]], texture2d<float> dye [[texture(8)]], texture2d<float> skin [[texture(9)]], texture2d<float> when [[texture(10)]],
                               texture2d<float> colors2 [[texture(11)]], texture2d<float> amounts2 [[texture(12)]], texture2d<float> whole [[texture(13)]]) {
    float2 uv = in.uv, p = float2(uv.x, 1.0 - uv.y) * u.size;
    float3 wall = wallpaper.sample(smooth_, uv).rgb;

    // Unmelted things shiver just before they melt.
    float at = melts(p, u, when), since = u.time - at;
    bool melted = since > 0.0 && at <= u.stopped;
    float shiver = u.restoring < 0.0 ? smoothstep(-0.3, -0.16, since) * (1.0 - smoothstep(-0.16, -0.1, since)) : 0.0;
    float2 look = uv + shiver * 1.6 * float2(sin(p.y * 0.21 + u.time * 40.0), 0.0) / u.size;
    float4 solid = cut.sample(smooth_, uv, level(0.0));
    float3 still = picture.sample(smooth_, look).rgb;
    float keep = melted ? (1.0 - smoothstep(0.02, 0.5, since)) * (1.0 - smoothstep(0.1, 0.5, solid.a)) : 1.0;   // shadows fade, things vanish at once
    float3 base = mix(wall, still, keep);

    float4 color = colors.sample(smooth_, uv) + colors2.sample(smooth_, uv);
    float2 amount = amounts.sample(smooth_, uv).rg + amounts2.sample(smooth_, uv).rg, b = soft.sample(smooth_, uv).rg;
    float wet = amount.x > 1e-4 ? saturate(amount.y / amount.x) : 0.0;

    // Drop shadow on the wallpaper.
    float shade = soft.sample(smooth_, uv - float2(0.0, 9.0) / u.size).g;
    base *= 1.0 - 0.22 * smoothstep(0.05, 0.9, shade);

    float4 piece = whole.sample(smooth_, uv);
    base = base * (1.0 - piece.a) + piece.rgb;

    float2 even = skin.sample(smooth_, uv).rg;   // smooths out bumps from single drops
    float smoothed = even.x > 1e-4 ? smoothstep(0.3, 0.9, even.y / even.x) : 0.0, full = mix(amount.x, even.x, smoothed);
    // Closes pinholes deep inside.
    if (b.g > 0.8) { float shut = smoothstep(0.8, 0.88, b.g); full = max(full, shut); wet = max(wet, shut); }
    if (full > 0.01) {
        float level_ = mix(0.36, 0.30, smoothed), edge = max(fwidth(full), 0.02), body = smoothstep(level_ - edge, level_ + edge, full);
        wet = max(wet, smoothed * step(amount.x, 0.05));
        float3 c = color.a > 1e-4 ? color.rgb / color.a : still;
        c = c * (1.0 - piece.a) + piece.rgb;

        // Rounded edges: the slope refracts what's behind and catches the light.
        float2 px = 2.0 / u.size;
        float2 slope = float2(soft.sample(smooth_, uv + float2(px.x, 0)).r - soft.sample(smooth_, uv - float2(px.x, 0)).r,
                              soft.sample(smooth_, uv - float2(0, px.y)).r - soft.sample(smooth_, uv + float2(0, px.y)).r);
        float deep = smoothstep(0.45, 0.98, b.r);
        float tilt = sqrt(1.0 - deep) ;                       // 1 at the edge, 0 inside
        float2 out_ = -slope / max(length(slope), 1e-4);
        tilt *= smoothstep(0.0, 0.05, length(slope));         // the middle of a small drop faces the viewer
        float3 n = normalize(float3(out_ * tilt, 0.55 + deep));
        float3 light = normalize(float3(-0.45, 0.85, 0.75));
        float shine = pow(max(dot(n, normalize(light + float3(0, 0, 1))), 0.0), 90.0) * smoothstep(0.95, 0.6, deep);
        float rim = pow(saturate(1.0 - n.z), 1.6);         // rounding can push n.z past 1
        float depth = smoothstep(0.55, 1.0, wide.sample(smooth_, uv).r);

        // Refracted wallpaper, with some colour fringing at the edges.
        float2 sway = float2(noise(p / 52.0 + float2(0.0, u.time * 0.55)), noise(p / 52.0 + float2(7.3, -u.time * 0.5))) - 0.5;
        float2 bend = (float2(n.x, -n.y) * 44.0 * tilt + sway * 16.0 * deep + float2((0.5 - uv.x) * 40.0, -18.0) * deep) / u.size;
        float3 through = float3(behind(uv + bend * 0.93, u, picture, wallpaper, when).r,
                                behind(uv + bend, u, picture, wallpaper, when).g,
                                behind(uv + bend * 1.07, u, picture, wallpaper, when).b);
        through *= mix(float3(0.96, 0.99, 1.0), float3(0.74, 0.90, 0.95), depth);
        // Light from the surface, fading with depth.
        float grey = dot(through, float3(0.3, 0.6, 0.1));
        through += float3(0.42, 0.80, 1.0) * mix(0.11, 0.025, depth) * (1.0 - grey);

        // Ink, hanging in it.
        float4 drawn = dye.sample(smooth_, uv + (sway * 6.0 * deep - float2(n.x, -n.y) * 16.0 * tilt) / u.size);
        float3 hue = drawn.a > 1e-3 ? drawn.rgb / drawn.a : 0.0;
        hue = max(mix(float3(dot(hue, float3(0.3, 0.6, 0.1))), hue, 1.2), 0.0);
        // Thin haze clears; threads stay.
        float thick = drawn.a * mix(1.0, smoothstep(0.0, 0.7, drawn.a), 0.35 * smoothstep(1.0, 5.0, u.time - u.landing - u.last));
        float3 liquid = mix(through, hue, 0.94 * thick);
        float4 thing = whole.sample(smooth_, uv + (sway * 9.0 * deep - float2(n.x, -n.y) * 12.0 * tilt) / u.size);
        liquid = liquid * (1.0 - thing.a) + thing.rgb;
        liquid = mix(liquid, hue, 0.30 * thick * thing.a);   // some ink is in front

        // Caustics inside, a highlight along the surface.
        float net = caustics(p / 310.0 + sway * 0.12, u.time * 0.55);
        liquid += net * (0.22 + 0.55 * dot(liquid, float3(0.3, 0.6, 0.1))) * mix(1.0, 0.35, depth) * deep * float3(0.85, 1.0, 1.0);
        liquid *= 1.0 + 0.25 * n.y * tilt;
        liquid += rim * (0.03 + 0.55 * saturate(n.y) * saturate(n.y) + 0.16 * saturate(-n.y)) + shine * 0.95;
        // The whirlpool: a funnel of air down to the drain, seen through the liquid in front of it.
        float down = in.level - p.y, tip = in.level * 1.02 * smoothstep(0.0, 0.7, u.restoring);
        if (u.restoring > 0.0 && down > 0.0 && down < tip) {
            float settled = smoothstep(0.6, 1.2, u.time - u.landing - u.last);   // no funnel while things still fall
            float turn = u.restoring * 11.0, narrow = 0.013 * u.size.x * smoothstep(0.0, 90.0, in.level) * settled;
            float r = narrow * sqrt(in.level / (down + 3.0)) * sqrt(saturate((tip - down) / (0.35 * tip)));
            float x = p.x - u.size.x * 0.5 - 0.35 * narrow * sin(turn * 0.8 - down * 0.022) * smoothstep(0.0, 60.0, down), q = x / max(r, 0.5);
            float inside = smoothstep(1.0 + 1.2 / max(r, 0.5), 1.0 - 1.2 / max(r, 0.5), abs(q)) * smoothstep(0.0, 2.0, r);
            // It spins faster where it's narrow, which winds the streaks into spirals.
            float round = asin(clamp(q, -1.0, 1.0)), wound = round + turn + 5.5 * log(down + 14.0);
            float streak = 0.5 + 0.5 * sin(wound * 2.0) * (0.6 + 0.4 * sin(wound * 5.0 + down * 0.05));
            float2 far = float2(u.size.x * 0.5 + (70.0 + 50.0 * cos(wound)) * (sin(wound) > 0.0 ? 1.0 : -1.0), p.y);
            float4 wrapped = dye.sample(smooth_, uvOf(far, u));
            float3 air = behind(uv + float2(-q * abs(q) * 60.0, 8.0) / u.size, u, picture, wallpaper, when) * 0.72;
            air = mix(air, wrapped.a > 1e-3 ? wrapped.rgb / wrapped.a : air, 0.75 * wrapped.a * streak);
            float glint = pow(saturate(1.0 - abs(q + 0.55) * 3.2), 2.0) + 0.5 * pow(saturate(1.0 - abs(q - 0.72) * 5.0), 2.0);
            air += float3(0.75, 0.95, 1.0) * (0.34 * pow(abs(q), 5.0) + 0.28 * glint * (0.4 + 0.6 * streak) + 0.20 * pow(streak, 3.0));
            air *= 1.0 - 0.35 * smoothstep(0.55, 0.85, abs(q)) * (1.0 - smoothstep(0.85, 1.0, abs(q)));
            liquid = mix(liquid, air, inside * smoothstep(0.0, 10.0, down));
        }
        base = mix(base, mix(c, liquid, wet), body);
    }

    if (u.restoring > 0.0) base = mix(base, after.sample(smooth_, uv).rgb, smoothstep(DRAIN, HOME - 0.04, u.restoring));
    return float4(base, 1.0);
}
"""
