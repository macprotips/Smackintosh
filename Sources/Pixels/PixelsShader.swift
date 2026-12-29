let pixelsShader = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float4x4 view;
    float2 size, pointer, burst;            // on the board, in points from its middle
    float2 finger, wind;                    // the pointer and its speed on the screen, from the middle
    uint2 grid;                             // cells, with those beyond the edges of the screen
    float cell, eye, time, passed;
    float push, press, blast, rise;         // how the pointer is used, blast: 1 for a click, less while digging; how far the city has risen
    float real, block, scale, slap;         // real: how much it's lit; block: how far the flat pixels have grown, in seconds
    float3 sun; float back;
    float zoom, sway, home; uint step;      // home: how far loose cubes are on their way back; step: counts up
    float4 walls[5];                        // the edges of the screen and a glass in front, as planes facing inwards
    float3 fall; uint shades, stir;         // gravity on the board; whether this step casts the loose cubes' shadows; whether gravity has turned
};
/// One column of the city.
struct Cube { float3 look; float risen, seed, tall; };
/// A cube knocked loose, or one of the eight bits it breaks into. at.w: half its size, 0 for none; speed.w: how lit it is;
/// fuse: seconds until it bursts in the air, 0 for never.
struct Loose { float4 at, speed, turn, spin, look; float2 home; float seed, fuse; };     // spin.w: how long it has kept still
constant uint MOST = 49152, SPARE = 7000;   // the oldest make room for new ones
constexpr sampler smooth_(filter::linear, mip_filter::linear, address::mirrored_repeat);
constant float FLOOR = -70.0, GRIP = 0.9, EASE = 60.0, HOLD = 80.0;      // GRIP: friction; EASE: how fast overlaps are undone; HOLD: the speed a settled heap shrugs off

static float hash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
static float2 placeOf(uint i, constant U &u) { return (float2(i % u.grid.x, i / u.grid.x) + 0.5 - float2(u.grid) * 0.5) * u.cell; }
static float4 mul(float4 a, float4 b) { return float4(a.w * b.xyz + b.w * a.xyz + cross(a.xyz, b.xyz), a.w * b.w - dot(a.xyz, b.xyz)); }
static float3 turned(float3 v, float4 q) { return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v); }
static float3 onBoard(float3 v, constant U &u) { return (transpose(u.view) * float4(v, 0.0)).xyz; }
static float2 onScreen(float3 p, constant U &u) { float4 w = u.view * float4(p, 1.0); return w.xy * u.eye * u.zoom / (u.eye - w.z); }
/// How high a column stands at `i`, or the board's own height beyond its edge.
static float high(int2 g, constant U &u, const device float2 *heights) {
    if (g.x < 0 || g.y < 0 || g.x >= int(u.grid.x) || g.y >= int(u.grid.y)) return 0.0;
    return heights[g.y * int(u.grid.x) + g.x].x;
}

// MARK: The city

/// Its colours come from the picture. Things stand tall, the wallpaper lies low; brighter parts are a little higher.
kernel void plan(constant U &u [[buffer(0)]], device Cube *cubes [[buffer(1)]], device float2 *heights [[buffer(2)]], device float2 *next [[buffer(3)]],
                 texture2d<float> picture [[texture(0)]], texture2d<float> cut [[texture(1)]], uint i [[thread_position_in_grid]]) {
    float2 p = placeOf(i, u), uv = float2(p.x, -p.y) / u.size + 0.5;
    float detail = log2(u.cell * u.scale);
    float3 c = picture.sample(smooth_, uv, level(detail)).rgb;
    bool out = any(abs(p) > u.size * 0.5);
    float thing = cut.sample(smooth_, uv, level(detail)).a, around = cut.sample(smooth_, uv, level(detail + 1.6)).a, light = dot(c, float3(0.3, 0.59, 0.11));
    Cube k;
    k.look = c;
    k.seed = hash(float2(i % 911, i / 911) + 0.5);
    k.tall = (4.0 + 20.0 * light + 5.0 * k.seed) + (thing * 26.0 + around * 34.0 * thing + 12.0 * light * thing) * (out ? 0.3 : 1.0);
    k.risen = 0.0;
    cubes[i] = k;
    heights[i] = 0.0; next[i] = 0.0;
}

kernel void spring(constant U &u [[buffer(0)]], device Cube *cubes [[buffer(1)]], const device float2 *from [[buffer(2)]], device float2 *to [[buffer(3)]],
                   device Loose *loose [[buffer(4)]], device atomic_uint &born [[buffer(5)]], device atomic_uint *shade [[buffer(6)]],
                   device atomic_uint *knock [[buffer(7)]], uint i [[thread_position_in_grid]]) {
    int2 g = int2(i % u.grid.x, i / u.grid.x);
    float2 p = placeOf(i, u), h = from[i];
    device Cube &k = cubes[i];
    float dt = u.passed;
    // Cast anew every frame, until the cubes fly home: then what's left fades.
    atomic_store_explicit(&shade[i], u.home > 0.0 ? uint(float(atomic_load_explicit(&shade[i], memory_order_relaxed)) * exp(-9.0 * dt)) : 0, memory_order_relaxed);

    // Columns are springs that pull on their neighbours, so a push travels on as a wave.
    float around = 0.0;
    around += high(clamp(g + int2(1, 0), 0, int2(u.grid) - 1), u, from) + high(clamp(g - int2(1, 0), 0, int2(u.grid) - 1), u, from);
    around += high(clamp(g + int2(0, 1), 0, int2(u.grid) - 1), u, from) + high(clamp(g - int2(0, 1), 0, int2(u.grid) - 1), u, from);
    float ground = 0.0, drop = 0.0;   // the shape at rest is left out, or steep edges would flatten
    int2 last = int2(u.grid) - 1;
    for (int n = 0; n < 4; n++) {
        int2 q = clamp(g + int2(n == 0 ? 1 : n == 1 ? -1 : 0, n == 2 ? 1 : n == 3 ? -1 : 0), 0, last);
        device Cube &o = cubes[q.y * int(u.grid.x) + q.x];
        ground += o.tall * o.risen;
        drop = max(drop, h.x - from[q.y * int(u.grid.x) + q.x].x);
    }
    float far = length(p) / length(u.size), start = saturate((u.rise - far * 1.5) * 1.6);
    k.risen = start;
    float aim = k.tall * k.risen;
    float2 swell = p / 150.0;
    aim += 5.5 * start * u.sway * (sin(swell.x + u.time * 1.1) + sin(swell.y * 1.3 - u.time * 0.9 + swell.x * 0.6));
    float pull = 120.0 * (aim - h.x) - 7.0 * h.y + 700.0 * ((around - ground) - 4.0 * (h.x - k.tall * k.risen)) * start;
    float d = distance(p, u.pointer);
    pull -= u.push * exp(-d * d / 1500.0);             // passing over it presses it down
    if (u.press > 0.0) pull += (-30.0 - h.x) * 900.0 * u.press * smoothstep(75.0, 35.0, d) - 40.0 * h.y * smoothstep(75.0, 35.0, d);
    float2 v = float2(h.x, h.y + pull * dt);
    v.y -= min(float(atomic_exchange_explicit(&knock[i], 0, memory_order_relaxed)) * 0.01, 420.0);     // what fell on it
    if (u.slap > 0.0) v.y += u.slap * (120.0 + 330.0 * k.seed) * start;
    float ring = distance(p, u.burst);
    if (u.blast > 0.0 && ring < 170.0 * u.blast) v.y += u.blast * 900.0 * smoothstep(170.0, 60.0, ring / u.blast) * (0.4 + 0.6 * k.seed);
    v.x = clamp(v.x + v.y * dt, FLOOR + 10.0, 260.0);

    // A blast digs a crater that stays, with a raised rim, and everything dug out flies off as cubes. A slap shakes a few
    // loose, mostly from edges.
    float wide = (92.0 + 26.0 * k.seed) * max(u.blast, 0.1), r = hash(float2(k.seed * 917.0, u.time)), dug = 0.0;
    if (u.blast > 0.0 && ring < wide) dug = (14.0 + 48.0 * (1.0 - ring * ring / (wide * wide))) * (0.3 + 0.7 * u.blast);
    else if (u.blast > 0.0 && ring < wide * 1.4) k.tall = max(k.tall, min(k.tall + 11.0 * u.blast * (0.4 + 0.6 * k.seed) * (1.4 - ring / wide) / 0.4, 100.0));
    else if (u.slap > 0.0 && k.tall > 30.0 && r > (drop > 20.0 ? 0.75 : 0.97)) dug = u.cell;
    dug = min(dug, k.tall + 58.0);
    if (dug > u.cell * 0.5 && start > 0.9) {
        k.tall -= dug;
        int cubes = clamp(int(round(dug / u.cell)), 1, 5);
        for (int n = 0; n < cubes; n++) {
            float a = hash(float2(k.seed * 311.0 + float(n) * 7.0, u.time)), b = hash(float2(k.seed * 577.0 + float(n) * 3.0, u.time + 4.0)), c = hash(float2(a * 97.0, b * 89.0));
            float2 away = (p - u.burst) / max(ring, 6.0), stray = float2(a, b) - 0.5;
            float deep = 1.0 - 0.13 * float(n);        // the top flies fastest
            float force = u.blast > 0.0 ? 1.0 - 0.6 * ring / wide : 0.0;
            Loose o;
            o.at = float4(p, h.x - u.cell * (float(n) + 0.5), u.cell * 0.5);
            o.speed = u.blast > 0.0 ? float4((away * (110.0 + 380.0 * a * a) * min(1.0, ring / 40.0) + stray * 210.0) * deep, (300.0 + 720.0 * b) * force * deep * (0.55 + 0.45 * u.blast) + 60.0, 1.0)
                                    : float4(stray * 320.0, 260.0 + 340.0 * c, 1.0);
            o.turn = float4(0, 0, 0, 1);
            o.spin = float4((float3(b, c, a) - 0.5) * 26.0, 0.0);
            o.look = float4(k.look, 0.0);
            o.home = p; o.seed = c; o.fuse = u.blast > 0.0 && fract(c * 13.0) < 0.16 * force ? 0.05 + 0.5 * fract(c * 29.0) : 0.0;
            loose[atomic_fetch_add_explicit(&born, 1, memory_order_relaxed) % MOST] = o;
        }
        v = float2(h.x - dug, 0.0);
    }
    to[i] = v;
}

// MARK: Loose cubes

// Each is a ball to the others and to the city's columns, and drawn as a cube. Every step moves them all, sorts them into
// a grid, pushes apart those that overlap, then settles them against the city and the edges of the screen.
/// What `part` found. note: 0 alone, 1 touching, 2 a cube that hit a heap, 3 asleep; fast: the fastest thing touching it.
struct Pushed { float3 at; float note, fast, dark; };
static uint slot(int3 c) { return uint(c.x & 255) | uint(c.y & 255) << 8 | uint(c.z & 31) << 16; }

kernel void move(constant U &u [[buffer(0)]], const device Loose *loose [[buffer(1)]], device float4 *ahead [[buffer(2)]], device atomic_uint *first [[buffer(3)]],
                 device uint *next [[buffer(4)]], uint i [[thread_position_in_grid]]) {
    Loose k = loose[i];
    if (k.at.w <= 0.0) { ahead[i] = 0.0; return; }
    float3 v = k.speed.xyz + u.fall * u.passed;
    // The pointer sweeps them along, and a click throws them about.
    float2 off = onScreen(k.at.xyz, u) - u.finger;
    float d = length(off);
    if (d < 46.0) v += onBoard(float3(u.wind * 0.9 + off / max(d, 1.0) * min(length(u.wind), 500.0) * 0.4, 0.0), u) * (1.0 - d / 46.0) * u.passed * 22.0;
    if (u.blast > 0.0 && d < 120.0 && k.at.w < u.cell * 0.4)
        v += onBoard(float3(off / max(d, 1.0) * 260.0 + float2(0.0, 420.0 + 420.0 * k.seed), 330.0 * fract(k.seed * 7.0)), u) * (1.0 - d / 120.0) * u.blast;
    if (u.slap > 0.0) v -= u.fall * u.slap * (0.12 + 0.2 * k.seed);
    v *= min(1.0, 2300.0 / max(length(v), 1.0));
    float3 p = k.at.xyz + v * u.passed;
    ahead[i] = float4(p, k.at.w);
    next[i] = atomic_exchange_explicit(&first[slot(int3(floor(p / (u.cell * 0.5))))], u.step << 16 | i, memory_order_relaxed);
}

kernel void part(constant U &u [[buffer(0)]], const device Loose *loose [[buffer(1)]], const device float4 *ahead [[buffer(2)]], const device uint *first [[buffer(3)]],
                 const device uint *next [[buffer(4)]], device Pushed *apart [[buffer(5)]], uint i [[thread_position_in_grid]]) {
    float4 me = ahead[i];
    if (me.w <= 0.0) return;
    // At rest, it only looks around every fourth step.
    float3 went = me.xyz - loose[i].at.xyz;
    bool asleep = all(loose[i].speed.xyz == 0.0);
    if (((u.step + i) & 3) != 0 && asleep && length(went) < length(u.fall) * u.passed * u.passed * 1.5) { apart[i].note = 3.0; return; }
    bool big = me.w > u.cell * 0.4;
    int3 c = int3(floor(me.xyz / (u.cell * 0.5)));
    int reach = big ? 2 : 1;
    float3 push = 0.0;
    float touching = 0.0, dark = 0.0, hit = 0.0, fast = 0.0;
    float3 down = normalize(u.fall);
    for (int z = -reach; z <= reach; z++) for (int y = -reach; y <= reach; y++) for (int x = -reach; x <= reach; x++) {
        uint at = first[slot(c + int3(x, y, z))];
        for (int n = 0; n < 12 && at >> 16 == u.step; n++) {
            uint j = at & 0xffff;
            at = next[j];
            if (j == i) continue;
            float4 o = ahead[j];
            bool bigger = o.w > u.cell * 0.4;
            if (bigger && !big) continue;           // a cube that lands on bits breaks; they needn't make way
            float3 d = me.xyz - o.xyz;
            float l = length(d), over = me.w + o.w - l;
            float3 way = l > 1e-3 ? d / l : normalize(float3(float(i % 7) - 3.0, float(j % 5) - 2.0, 1.0));
            dark += saturate(dot(-way, normalize(u.sun + float3(0, 0.5, 0)))) * saturate(1.0 + over / me.w);
            if (over <= 0.0) continue;
            float3 its = o.xyz - loose[j].at.xyz, slid = went - its;
            if (big && !bigger) hit = max(hit, length(went) / u.passed);
            fast = max(fast, length(its) / u.passed);
            // The upper one makes way for the lower, and whatever is at rest stays put: heaps stand firm from the bottom up.
            // Two at rest share one overlap between them; undoing it twice would open gaps for them to fall back into.
            bool rests = all(loose[j].speed.xyz == 0.0);
            float share = rests && !asleep ? 1.0 : 0.5 + (rests ? 0.5 : 0.35) * dot(way, -down);
            // It stops them closing in, but eases them apart if they already overlap, or they'd fly off.
            float into = dot(slid, way);
            over = min(over, max(-into, 0.0) + EASE * u.passed + over * 0.12);
            slid -= way * into;
            push += way * over * share - slid * 0.5 * min(1.0, GRIP * over / max(length(slid), 1e-5));
            touching += 1.0;
        }
    }
    if (touching > 0.0) push *= 1.5 / max(touching, 1.5);
    push *= min(1.0, me.w * 0.25 / max(length(push), 1e-4));
    Pushed found = { me.xyz + push, hit > 260.0 ? 2.0 : touching > 0.0 ? 1.0 : 0.0, fast, saturate(dark * 0.42) };
    apart[i] = found;
}

/// A loose cube's shadow, thrown across the city.
static void cast(float3 p, float weight, constant U &u, const device float2 *heights, device atomic_uint *shade) {
    if (u.shades == 0) return;
    float2 half_ = float2(u.grid) * 0.5;
    float under = high(int2(floor(p.xy / u.cell + half_)), u, heights), up = max(p.z - under, 0.0);
    float2 q = (p.xy - u.sun.xy / u.sun.z * min(up, 260.0)) / u.cell + half_ - 0.5, f = fract(q);
    weight *= 2000.0 * exp(-up / 170.0);
    for (int n = 0; n < 4; n++) {
        int2 c = int2(floor(q)) + int2(n & 1, n >> 1);
        if (any(c < 0) || any(c >= int2(u.grid))) continue;
        float2 share = mix(1.0 - f, f, float2(n & 1, n >> 1));
        atomic_fetch_add_explicit(&shade[c.y * int(u.grid.x) + c.x], uint(weight * share.x * share.y), memory_order_relaxed);
    }
}

struct Touch { float3 p, old, normal; float hard; bool any; };
/// Moves it out along `n`, with friction, and notes the hardest hit.
static void meet(thread Touch &t, float3 n, float over, float3 came) {
    t.p += n * over;
    float3 slid = t.p - t.old;
    slid -= n * dot(slid, n);
    t.p -= slid * min(1.0, 0.6 * over / max(length(slid), 1e-5));
    float hard = -dot(came, n);
    if (!t.any || hard > t.hard) { t.hard = hard; t.normal = n; }
    t.any = true;
}

kernel void settle(constant U &u [[buffer(0)]], device Loose *loose [[buffer(1)]], const device float4 *ahead [[buffer(2)]], const device Pushed *apart [[buffer(5)]],
                   const device float2 *heights [[buffer(6)]], device atomic_uint &born [[buffer(7)]], device atomic_uint *shade [[buffer(8)]], device atomic_uint *knock [[buffer(9)]],
                   texture2d<float> picture [[texture(0)]], uint i [[thread_position_in_grid]]) {
    if (ahead[i].w <= 0.0) return;
    Loose k = loose[i];
    Pushed found = apart[i];
    float r = k.at.w, dt = u.passed, note = found.note;
    float heavy = r > u.cell * 0.4 ? 0.8 : 0.22;
    if (note == 3.0) { cast(k.at.xyz, heavy, u, heights, shade); return; }
    float3 came = (ahead[i].xyz - k.at.xyz) / dt;
    Touch t = { found.at, k.at.xyz, float3(0, 0, 1), 0.0, false };
    bool big = r > u.cell * 0.4, beside = note >= 1.0, climbs = false;
    bool breaks = big && note == 2.0 && dot(u.walls[0], float4(t.p, 1.0)) < u.size.y * 0.25;     // not on a few bits caught higher up
    float lift = 0.0, dark = found.dark;

    // The columns under and around it are boxes.
    float2 half_ = float2(u.grid) * 0.5;
    int2 low = int2(floor((t.p.xy - r) / u.cell + half_)), most = int2(floor((t.p.xy + r) / u.cell + half_));
    for (int y = low.y; y <= most.y; y++) for (int x = low.x; x <= most.x; x++) {
        float top = high(int2(x, y), u, heights);
        float step = top - t.p.z + r;
        if (step <= 0.0) continue;
        bool below = all(int2(x, y) >= 0) && all(int2(x, y) < int2(u.grid));
        uint at = uint(y) * u.grid.x + uint(x);
        if (below) lift = max(lift, heights[at].y);
        float2 middle = (float2(x, y) + 0.5 - half_) * u.cell, in = t.p.xy - middle, near = clamp(in, -u.cell * 0.5, u.cell * 0.5);
        if (step < r * 1.4) {                       // it rides over low steps instead of catching on them
            if (length(in - near) < r * 0.8) {
                meet(t, float3(0, 0, 1), step, came); climbs = true;
                if (below && came.z < -90.0) atomic_fetch_add_explicit(&knock[at], uint(-came.z * (big ? 22.0 : 3.0)), memory_order_relaxed);
            }
        } else if (all(in == near) && t.p.z < top) {       // inside: out by the shortest open way
            float least = top - t.p.z;
            float3 n = float3(0, 0, 1);
            for (int s = 0; s < 4; s++) {
                float2 w = s == 0 ? float2(1, 0) : s == 1 ? float2(-1, 0) : s == 2 ? float2(0, 1) : float2(0, -1);
                float far = u.cell * 0.5 - dot(in, w);
                if (far < least && high(int2(x, y) + int2(w), u, heights) < t.p.z) { least = far; n = float3(w, 0); }
            }
            meet(t, n, min(least + r, u.cell), came);
        } else {
            float3 d = float3(in - near, max(t.p.z - top, 0.0));
            float l = length(d);
            if (l < r && l > 1e-4) meet(t, d / l, r - l, came);
        }
    }
    for (int s = 0; s < 5; s++) {
        float over = r - dot(u.walls[s], float4(t.p, 1.0));
        if (over <= 0.0) continue;
        meet(t, u.walls[s].xyz, over, came);
        breaks = breaks || (big && s < 3);
    }
    if (k.fuse > 0.0) { k.fuse -= dt; if (k.fuse <= 0.0) { k.fuse = 0.0; breaks = breaks || big; } }
    float3 v = (t.p - k.at.xyz) / dt;
    if (climbs) v.z = min(v.z, max(came.z, 90.0));
    if (t.any && t.hard > 70.0) v += t.normal * t.hard * (big ? 0.38 : 0.30);
    // At rest: slower than gravity alone would start it. What has only crept for half a second holds, as a heap does,
    // until it is hit, pushed by the pointer or a slap, loses its support, or gravity turns.
    bool touching = t.any || beside, still = all(k.speed.xyz == 0.0);
    bool falls = still && dot(v, came) > 0.5 * dot(came, came);     // it lay still, and nothing stopped it this time
    bool pushed = length(came - k.speed.xyz - u.fall * dt) > 0.2 * length(u.fall) * dt;
    k.spin.w = !touching || falls || pushed || u.stir != 0 || length(v) > HOLD ? 0.0 : k.spin.w + dt;
    if (touching && (length(v) < 1440.0 * dt || k.spin.w > 0.5)) { t.p = k.at.xyz; v = 0.0; k.fuse = 0.0; }
    // Nothing leaves faster than it or what hit it came, unless a column throws it: pushing overlaps apart adds no speed.
    float most_ = min(max(max(length(came), found.fast), EASE) + lift, 2300.0);
    v *= min(1.0, most_ / max(length(v), 1.0));

    // It rolls over what it touches, and squares up as it comes to rest.
    if (t.any) k.spin.xyz = mix(k.spin.xyz, cross(t.normal, v) / r * smoothstep(6.0, 24.0, length(v)), 0.25);     // not from the last twitches in a heap
    else if (beside) k.spin.xyz *= exp(-dt * 9.0);
    k.spin.xyz *= min(1.0, 24.0 / max(length(k.spin.xyz), 1e-3));
    float3 turn = k.spin.xyz * dt;
    if (t.any || beside) {
        float3 square = 0.0;
        for (int a = 0; a < 3; a++) {
            float3 e = turned(float3(a == 0, a == 1, a == 2), k.turn), f = abs(e);
            float3 to = f.x > f.y && f.x > f.z ? float3(sign(e.x), 0, 0) : f.y > f.z ? float3(0, sign(e.y), 0) : float3(0, 0, sign(e.z));
            square += cross(e, to);
        }
        turn += square * dt * 7.0 * smoothstep(90.0, 10.0, length(v));
    }
    k.turn = normalize(mul(float4(turn * 0.5, 1.0), k.turn));
    k.at.xyz = t.p;
    // The oldest shrink away before their places are needed.
    if ((i + MOST - atomic_load_explicit(&born, memory_order_relaxed) % MOST) % MOST < SPARE) { k.at.w *= exp(-dt * 12.0); if (k.at.w < 0.3) k.at.w = 0.0; }
    k.speed = float4(v, mix(k.speed.w, 1.0 - 0.8 * dark, min(1.0, dt * 14.0)));

    cast(k.at.xyz, heavy, u, heights, shade);

    if (!breaks) { loose[i] = k; return; }
    // At the bottom it breaks into the finer pixels it was made of.
    Loose o = k;
    for (int n = 0; n < 8; n++) {
        float3 corner = float3(n & 1 ? 0.5 : -0.5, n & 2 ? 0.5 : -0.5, n & 4 ? 0.5 : -0.5);
        float a = hash(float2(k.seed * 419.0 + float(n), 3.0)), b = hash(float2(k.seed * 733.0 + float(n), 5.0)), c = hash(float2(a * 91.0, b * 83.0));
        o.at = float4(k.at.xyz + turned(corner * r, k.turn), r * 0.5);
        o.home = k.home + corner.xy * r;
        o.look.rgb = picture.sample(smooth_, float2(o.home.x, -o.home.y) / u.size + 0.5, level(log2(r * u.scale))).rgb;
        o.speed.xyz = v * (0.35 + 0.5 * a) + turned(corner, k.turn) * 210.0 + t.normal * (40.0 + 260.0 * b * b) + (float3(c, a, b) - 0.5) * 130.0;
        o.spin = float4((float3(a, b, c) - 0.5) * 34.0, 0.0);
        o.seed = c; o.fuse = 0.0;
        loose[n == 0 ? i : atomic_fetch_add_explicit(&born, 1, memory_order_relaxed) % MOST] = o;
    }
}

// MARK: Drawing

struct Face { float4 at [[position]]; float3 place, normal; float2 across; float3 look [[flat]]; float top [[flat]]; float2 middle [[flat]]; float flying [[flat]]; float open [[flat]]; };
constant float3 WAYS[5] = { float3(0, 0, 1), float3(1, 0, 0), float3(-1, 0, 0), float3(0, 1, 0), float3(0, -1, 0) };

static float4 project(float3 p, constant U &u) {
    float4 w = u.view * float4(p, 1.0);
    return float4(w.xy * 2.0 / u.size * u.eye * u.zoom, (0.5 - w.z / 1600.0) * (u.eye - w.z), u.eye - w.z);
}
static float2 cornerOf(uint v) {
    float2 c = float2(float3(0, 1, 1)[v % 3], float3(0, 0, 1)[v % 3]);
    return (v >= 3 ? 1.0 - c : c) * 2.0 - 1.0;
}
vertex Face cubeVertex(uint v [[vertex_id]], uint i [[instance_id]], constant U &u [[buffer(0)]], const device Cube *cubes [[buffer(1)]],
                       const device float2 *heights [[buffer(2)]]) {
    Face o;
    float3 n = WAYS[v / 6], s = abs(n.z) > 0.5 ? float3(1, 0, 0) : float3(-n.y, n.x, 0);
    float2 c = cornerOf(v % 6), p = placeOf(i, u);
    float3 corner = n + s * c.x + cross(n, s) * c.y;
    float h = heights[i].x;
    o.across = c; o.look = cubes[i].look; o.flying = 0.0; o.open = 1.0;
    o.middle = p;
    o.place = float3(p + corner.xy * u.cell * 0.5, corner.z > 0.0 ? h : FLOOR);
    o.normal = n; o.top = h;
    o.at = project(o.place, u);
    return o;
}
/// Only the three sides that face the viewer.
vertex Face looseVertex(uint v [[vertex_id]], uint i [[instance_id]], constant U &u [[buffer(0)]], const device Loose *loose [[buffer(1)]]) {
    Face o;
    Loose k = loose[i];
    float2 c = cornerOf(v % 6);
    float3 at = k.at.xyz, eye = onBoard(float3(0, 0, u.eye), u);
    float size = k.at.w * 0.95;
    if (u.home > 0.0) {                             // back to where it came from, some a little later
        float e = smoothstep(0.0, 1.0, saturate(u.home * 1.35 - 0.35 * k.seed));
        at = mix(at, float3(k.home, 0.5 - k.at.w), e) + float3(0, 0, sin(e * 3.1416) * (30.0 + 90.0 * k.seed));
        k.turn = normalize(mix(k.turn * (k.turn.w < 0.0 ? -1.0 : 1.0), float4(0, 0, 0, 1), e));
        size = mix(size, k.at.w, e);
        k.speed.w = mix(k.speed.w, 1.0, e);
    }
    uint a = v / 6;
    float3 n = float3(a == 0, a == 1, a == 2), s = n.yzx;
    if (dot(turned(n, k.turn), eye - at) < 0.0) n = -n;
    o.across = c; o.look = k.look.rgb; o.flying = 1.0; o.open = k.speed.w;
    o.place = at + turned(n + s * c.x + abs(n.zxy) * c.y, k.turn) * size;
    o.normal = turned(n, k.turn); o.top = at.z; o.middle = at.xy;
    o.at = k.at.w > 0.0 ? project(o.place, u) : float4(-2, -2, 0, 1);
    return o;
}

fragment float4 cubeFragment(Face in [[stage_in]], constant U &u [[buffer(0)]], const device float2 *heights [[buffer(2)]],
                             const device uint *shade [[buffer(3)]]) {
    float3 n = normalize(in.normal), p = in.place;
    float2 g = p.xy / u.cell + float2(u.grid) * 0.5;
    bool flat = n.z > 0.5 && in.flying < 0.5;

    // The sun's shadow: a walk across the city towards the light.
    float shadow = 1.0;
    float2 way = u.sun.xy / max(length(u.sun.xy), 1e-3);
    float climb = u.sun.z / max(length(u.sun.xy), 1e-3) * u.cell;
    float2 q = g + n.xy * 0.05 + way * 0.02;
    for (int s = 1; s <= 11; s++) {
        float far = float(s) * 0.62, need = p.z + climb * far;
        float2 at = q + way * far;
        int2 c = int2(floor(at));
        if (in.flying < 0.5 && all(c == int2(floor(in.middle / u.cell + float2(u.grid) * 0.5)))) continue;
        shadow = min(shadow, 1.0 - smoothstep(0.0, 9.0 + far * 1.5, high(c, u, heights) - need));
    }
    if (in.flying < 0.5) {                          // loose cubes' shadows
        float2 a = g + n.xy * 0.3 - 0.5, f = fract(a);
        float over = 0.0;
        for (int s = 0; s < 4; s++) {
            int2 c = clamp(int2(floor(a)) + int2(s & 1, s >> 1), 0, int2(u.grid) - 1);
            float2 w = mix(1.0 - f, f, float2(s & 1, s >> 1));
            over += float(shade[c.y * int(u.grid.x) + c.x]) * 0.001 * w.x * w.y;
        }
        shadow *= exp(-over * 1.1);
    }
    // Corners are darker where neighbours stand higher.
    float open = 1.0;
    if (flat) {
        int2 c = int2(floor(in.middle / u.cell + float2(u.grid) * 0.5));
        float2 f = in.across;
        for (int s = 0; s < 4; s++) {
            float2 d = s == 0 ? float2(1, 0) : s == 1 ? float2(-1, 0) : s == 2 ? float2(0, 1) : float2(0, -1);
            float over = saturate((high(c + int2(d), u, heights) - in.top) / 26.0);
            open *= 1.0 - 0.55 * over * pow(saturate(0.5 + 0.5 * dot(f, d)), 2.0);
        }
    } else if (in.flying > 0.5) {
        open = in.open; shadow *= in.open;
    } else {
        int2 c = int2(floor((in.middle + n.xy * u.cell) / u.cell + float2(u.grid) * 0.5));
        float foot = high(c, u, heights);
        open = mix(0.42, 1.0, smoothstep(0.0, 42.0, p.z - foot));
    }
    float sun = saturate(dot(n, u.sun)) * shadow;
    float3 lit = in.look * (float3(0.40, 0.43, 0.50) * (0.70 + 0.30 * n.z) * open + float3(1.08, 1.0, 0.88) * 0.66 * sun);
    // Rounded edges catch the light.
    float2 e = abs(in.across);
    float rim = smoothstep(0.80, 0.94, max(e.x, e.y));
    float3 tip = normalize(n + 0.75 * float3(flat ? in.across * step(0.84, e) : float2(0.0), flat ? 0.0 : step(0.8, in.across.y)));
    float glint = pow(saturate(dot(tip, normalize(u.sun + float3(0, 0, 1)))), 24.0);
    lit += (0.05 + 0.10 * in.look) * rim * (flat || in.flying > 0.5 ? 1.0 : 0.4) * (0.35 + 0.65 * shadow) + glint * rim * 0.16 * shadow;
    lit *= 1.0 - 0.18 * smoothstep(0.90, 1.0, max(e.x, e.y)) * (flat ? 1.0 : 0.0);
    // The board fades into the dark beyond the screen's edges.
    float2 past = max(abs(in.middle) - u.size * 0.5, 0.0);
    if (in.flying < 0.5) lit *= exp(-length(past) / 190.0);
    if (in.flying < 0.5) lit *= 0.96 + 0.08 * hash(floor(in.middle / u.cell) + 40.0);
    lit = min(lit, 0.8 + 0.2 * (1.0 - exp(-max(lit - 0.8, 0.0) / 0.2)));      // white keeps its shading
    return float4(mix(in.look, lit, u.real), 1.0);
}

struct Screen { float4 at [[position]]; float2 uv; };
vertex Screen fullVertex(uint v [[vertex_id]]) {
    Screen o;
    o.uv = float2((v << 1) & 2, v & 2);
    o.at = float4(o.uv.x * 2.0 - 1.0, 1.0 - o.uv.y * 2.0, 0.0, 1.0);
    return o;
}
/// The picture in ever larger flat pixels, which end up the size of the cubes. Each size spreads out from the middle.
fragment float4 flatFragment(Screen in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> picture [[texture(0)]], texture2d<float> after [[texture(1)]]) {
    float2 p = (in.uv - 0.5) * u.size, uv = in.uv;
    float detail = 0.0;
    for (int n = 0; n < 4; n++) {                   // an eighth, a quarter and half of a cube, then a whole one
        float size = u.cell / float(8 >> n);
        float2 middle = (floor(p / size) + 0.5) * size;
        if (u.block < 0.25 + 0.175 * float(n) + 0.18 * length(middle) / length(u.size * 0.5) + 0.05 * hash(middle + float(n))) continue;
        uv = middle / u.size + 0.5; detail = log2(size * u.scale);
    }
    float3 now = picture.sample(smooth_, uv, level(detail)).rgb;
    if (u.back > 0.0) now = mix(now, after.sample(smooth_, in.uv, level(0.0)).rgb, u.back);
    return float4(now, 1.0);
}
"""
