let holeShader = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float2 size, middle;
    float time, clock, scale, reach;
    float hole, bend, tilt, roll;
    float glow, dark, same, back;
    float4 waves;
    float pass, layer, edge, gone;
    float fed, shadows;
    float2 spare;
};
constexpr sampler smooth_(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
constexpr sampler flat_(filter::linear, address::clamp_to_edge);

/// The black disc is larger than the hole, as light passing close by is captured.
constant float BLACK = 1.4;

static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
/// Noise that repeats every `round` steps of y, for circles.
static float noise(float2 p, float round) {
    float2 i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    float a = fmod(i.y + 64.0 * round, round), b = fmod(a + 1.0, round);
    return mix(mix(hash(float2(i.x, a)), hash(float2(i.x + 1.0, a)), f.x), mix(hash(float2(i.x, b)), hash(float2(i.x + 1.0, b)), f.x), f.y);
}
static float2 turn(float2 v, float a) { float c = cos(a), s = sin(a); return float2(v.x * c - v.y * s, v.x * s + v.y * c); }
static float2 uvOf(float2 p, constant U &u) { return float2(p.x, u.size.y - p.y) / u.size; }

// MARK: Paths

/// Radius and angle `age` seconds after setting off from `r0`. Orbits speed up on the way in (Kepler) and shrink ever
/// faster.
static float2 fall(float r0, float age, constant U &u) {
    if (age <= 0.0) return float2(r0, 0.0);
    float lasts = 5.0 + 15.0 * r0 / u.reach, left = max(1.0 - age * age / (age + 1.5) / lasts, 0.0);
    return float2(r0 * sqrt(left), 7000.0 * lasts * pow(r0 * r0 + 6000.0, -0.75) * (1.0 - pow(left, 0.25)));
}

struct Spot { float2 at; float deep, bent; };

/// Projects a place on the orbital plane. `v` is measured from the hole, `z` is the height above the plane, `caught`
/// runs from 0 (screen) to 1 (orbit), and `other` gives the mirror image.
static Spot seen(float2 v, float z, float caught, bool other, constant U &u) {
    float r = length(v), slope = u.tilt * caught * (1.0 - smoothstep(u.hole * 3.0, u.hole * 9.5 + 1.0, r));
    float2 q = turn(v, -u.roll);
    float deep = q.y * sin(slope) + z * cos(slope);
    q.y = q.y * cos(slope) - z * sin(slope);
    q = turn(q, u.roll) * (1300.0 / max(1300.0 + deep, 300.0));   // perspective
    // Light from behind bends around the hole, more so from further back. Eased in to avoid a kink on either side of
    // the disc.
    float side = 0.5 + 0.5 * deep / sqrt(deep * deep + 0.7 * r * r + 1.0), behind = mix(1.0, side * side * side * side, smoothstep(0.0, 0.6, caught));
    float d = length(q), bent = u.bend * sqrt(behind) * exp(-d * d / (u.bend * u.bend * 60.0 + 1.0));
    float root = sqrt(d * d + 4.0 * bent * bent);
    Spot o;
    o.at = u.middle + (d > 1e-3 ? q / d : float2(0.0, 1.0)) * (other ? (d - root) : (d + root)) * 0.5;
    o.deep = deep + 9.0 * u.hole * (1.0 - smoothstep(0.1, 0.5, caught));   // nothing passes in front before it's loose
    o.bent = bent;
    return o;
}

static float4 clip(float2 p, constant U &u) { return float4(p / u.size * 2.0 - 1.0, 0.0, 1.0); }

/// 1 if this pass doesn't show it.
static bool hidden(float2 pixel, float deep, float bent, constant U &u) {
    float2 p = float2(pixel.x, u.size.y * u.scale - pixel.y) / u.scale;
    float d = distance(p, u.middle);
    if (u.pass > 0.0) return deep >= 0.0;
    return deep < 0.0 || d < u.hole * BLACK - 1.0 || (u.pass == 0.0 ? d < bent * 0.93 : d > bent * 1.05);
}

// MARK: The pieces

struct Tile { float2 at, middle; float start, seed; };   // seed: plus 2 for Dock icons
struct Flying { float4 at [[position]]; float2 uv, home; float deep, bent, heat, show, caught; };

/// `place` is the current position, `p` the one in the picture.
static Flying fly(float2 p, float2 place, float z, float age, constant U &u) {
    // What's caught follows the hole when it's moved.
    float caught = smoothstep(0.0, 4.5, age), r = length(place);
    Spot s = seen(place + (u.size * 0.5 - u.middle) * (1.0 - caught), z, caught, u.pass < 0.0, u);
    Flying o;
    o.show = (u.edge > 0.0 ? smoothstep(u.edge * 0.72, u.edge, r) : 1.0) * (u.pass < 0.0 ? 1.0 - smoothstep(0.0, 0.25, caught) : 1.0);   // no mirror image of falling icons
    o.at = clip(s.at, u);
    o.uv = uvOf(p, u);
    o.home = p - u.size * 0.5;
    o.deep = s.deep;
    o.bent = s.bent;
    o.caught = caught;
    o.heat = caught * (1.0 - smoothstep(u.hole * 1.3, u.hole * 4.6, r));
    return o;
}

/// Rings that carry the windows or the wallpaper, densest where they fall in. Corners are spaced evenly around their
/// current positions, or the winding would tear the mesh.
vertex Flying sheetVertex(uint v [[vertex_id]], uint ring [[instance_id]], constant U &u [[buffer(0)]]) {
    float r0 = mix(u.gone, u.reach * 1.001, pow((float(ring) + float(v & 1)) / 240.0, 2.0)), a = float(v >> 1) / 360.0 * 6.2831853, far = r0 / u.reach;
    float age = u.time - (u.layer > 0.0 ? 13.0 + 8.0 * far : 1.0 + 9.0 * far * (0.4 + 0.6 * far));
    float2 path = fall(r0, age, u);
    float2 now = float2(cos(a), sin(a));
    return fly(u.size * 0.5 + turn(now, -path.y) * r0, now * path.x, 0.0, age, u);
}

/// Icons fall whole, tumbling, then bend along their orbit and stretch into threads.
vertex Flying tileVertex(uint v [[vertex_id]], uint i [[instance_id]], constant U &u [[buffer(0)]], const device Tile *tiles [[buffer(1)]]) {
    Tile t = tiles[i];
    float2 p = t.at + float2(v & 1, v >> 1) * 4.0, m = t.middle - u.size * 0.5, off = p - t.middle;
    float age = u.time - t.start, r0 = max(length(m), 0.5), going = max(age, 0.0);
    float2 path = fall(r0, age, u), out = m / r0;
    if (t.seed >= 2.0) {   // pulled off the Dock
        t.seed -= 2.0;
        path.x *= 1.0 - 0.2 * smoothstep(0.0, 1.3, age);
    }
    float spin = (t.seed - 0.5) * 1.6 * going * going / (going + 3.0), whole = smoothstep(u.hole * 2.0, u.hole * 6.0, path.x);
    off = turn(off, t.seed * 6.0);
    float z = off.x * sin(spin) * whole;
    off.x *= mix(1.0, cos(spin), whole);
    off = turn(off, -t.seed * 6.0);
    float pulled = (1.0 - whole) * smoothstep(0.0, 3.0, age), longer = 1.0 + 15.0 * pulled * pulled;
    float along = dot(off, float2(-out.y, out.x)) * longer, across = dot(off, out) * pow(longer, -0.75);
    float2 straight = turn(out, path.y) * path.x + turn(off, path.y);
    // The near side runs ahead, which draws it into a spiral.
    float2 bent = turn(out, path.y + (along - dot(off, out) * 4.0 * pulled) / max(path.x, u.hole)) * max(path.x + across, 0.0);
    return fly(p, mix(straight, bent, pulled), z, age, u);
}

fragment float4 tileFragment(Flying in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> cut [[texture(0)]]) {
    if (hidden(in.at.xy, in.deep, in.bent, u)) discard_fragment();
    float4 c = cut.sample(smooth_, in.uv);
    if (u.layer > 0.0) c = float4(c.rgb * mix(1.0, c.a, u.shadows), 1.0);
    float2 rim = min(in.uv, 1.0 - in.uv) * u.size, fine = fwidth(in.home);
    c *= saturate(min(rim.x / max(fine.x, 1e-3), rim.y / max(fine.y, 1e-3)) + 0.5);   // the sheet ends at the screen edge
    float d = distance(float2(in.at.x, u.size.y * u.scale - in.at.y) / u.scale, u.middle), light = dot(c.rgb, float3(0.3, 0.6, 0.1));
    float3 own = c.rgb / max(max(c.r, max(c.g, c.b)), 0.05);
    if (u.pass <= 0.0) c *= saturate((d - u.hole * BLACK) * u.scale + 0.5);   // a clean edge
    // The surroundings darken, most of all near the hole.
    float shade = exp(-pow(max(d - u.bend * 0.986, 0.0) / (u.bend * 1.43 + 1.0), 1.5)) * smoothstep(0.0, 20.6, u.bend);
    if (u.layer < 0.0) shade *= 1.0 - 0.9 * smoothstep(0.0, 0.25, in.heat);   // icons light up instead
    c.rgb *= mix(1.0, u.layer > 0.0 ? mix(0.5, 0.72, in.caught) : 0.8, u.dark) * (1.0 - shade);
    // Stretched, it splits into glowing threads; those too fine to see blend.
    float round = 900.0, far = max(length(in.home), 1.0), a = (atan2(in.home.y, in.home.x) / 6.2831853 + 0.5) * round;
    float dense = max(fine.x, fine.y) / far / 6.2831853 * round;
    float strand = 0.4 * mix(noise(float2(far / 90.0, a / 5.0), round / 5.0), 0.5, smoothstep(1.6, 5.0, dense))
        + 0.35 * mix(noise(float2(far / 60.0, a), round), 0.5, smoothstep(0.35, 1.0, dense))
        + 0.25 * mix(noise(float2(far / 25.0, a * 3.0), round * 3.0), 0.5, smoothstep(0.12, 0.35, dense));
    float h = in.heat * smoothstep(0.0, 0.3, u.glow), wire = smoothstep(0.3, 0.68, strand);
    c *= mix(1.0, smoothstep(0.26, 0.58, strand), smoothstep(0.1, 0.8, h)) * in.show;
    // Shading that shows the motion even on blank windows; embers, then gold, close in.
    c.rgb *= mix(1.0, 0.36 + 1.12 * strand, 0.85 * in.caught) * mix(float3(1.0), float3(1.0, 0.7, 0.42), smoothstep(0.0, 0.5, h));
    if (u.layer < 0.0) c.rgb = mix(c.rgb, light * float3(1.0, 0.62, 0.3) * c.a, smoothstep(0.1, 0.6, h));   // the colour burns off
    float mine = 0.8 * (1.0 - smoothstep(0.0, 0.5, h));   // icons keep their colour until white hot
    float3 ember = mix(float3(1.0, 0.34, 0.07), float3(1.0, 0.72, 0.4), h) * mix(float3(1.0), own, 0.35);
    if (u.layer < 0.0) ember = mix(ember, own, mine);
    c.rgb += ember * wire * wire * c.a * (u.layer < 0.0 ? 0.45 + 0.55 * light : 0.15 + 0.85 * light) * (1.5 * h + 1.5 * h * h * h) * (u.layer < 0.0 ? 1.15 : 1.0);
    return c;
}

// MARK: The disc

struct Gas { float4 at [[position]]; float r, angle, deep, bent; };
constant float INNER = 1.42, OUTER = 4.4;

vertex Gas discVertex(uint v [[vertex_id]], uint ring [[instance_id]], constant U &u [[buffer(0)]]) {
    float part = (float(ring) + float(v & 1)) / 20.0;
    Gas o;
    o.r = mix(INNER, OUTER, part * part * 0.5 + part * 0.5);
    o.angle = float(v >> 1) / 240.0 * 6.2831853;
    Spot s = seen(float2(cos(o.angle), sin(o.angle)) * o.r * u.hole, 0.0, 1.0, u.pass < 0.0, u);
    o.at = clip(s.at, u);
    o.deep = s.deep;
    o.bent = s.bent;
    return o;
}

/// Streaks of gas. Two cross-faded copies, so they don't wind up endlessly.
static float gas(float r, float angle, float clock) {
    float sum = 0.0, speed = 3.4 * pow(r, -1.5);
    for (int k = 0; k < 2; k++) {
        float phase = fract(clock / 7.0 + 0.5 * float(k)), a = (angle - speed * phase * 7.0) / 6.2831853;
        float n = 0.42 * noise(float2(r * 5.0 + 31.0 * float(k), a * 7.0), 7.0) + 0.34 * noise(float2(r * 21.0 - 17.0 * float(k), a * 4.0), 4.0)
            + 0.24 * noise(float2(r * 58.0, a * 5.0), 5.0);
        sum += n * (1.0 - abs(2.0 * phase - 1.0));
    }
    return sum;
}

fragment float4 discFragment(Gas in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> diet [[texture(0)]]) {
    if (hidden(in.at.xy, in.deep, in.bent, u)) discard_fragment();
    float out = saturate((in.r - INNER) / (OUTER - INNER)), n = gas(in.r, in.angle, u.clock);
    float thick = smoothstep(0.0, 0.07, out) * pow(1.0 - out, 1.4) * smoothstep(0.18 + 0.3 * out, 0.75, n) * u.glow;
    // White hot inside; further out, the colours of what fell in last.
    float3 food = diet.sample(flat_, float2((u.fed + 1.0 - 3.0 * (1.0 - out)) / (128.0 * 0.35), 0.5)).rgb;
    food /= max(max(food.r, max(food.g, food.b)), 0.05);
    float3 hot = mix(float3(1.0, 0.8, 0.54), float3(1.0, 0.4, 0.1), smoothstep(0.0, 0.5, out));
    float3 c = mix(hot, food * float3(1.0, 0.85, 0.7), 0.4 * smoothstep(0.08, 0.5, out));
    // Doppler beaming: the approaching side is brighter and bluer.
    float coming = -cos(in.angle - u.roll) * pow(in.r / INNER, -0.5);
    c *= pow(1.0 + 0.34 * coming, 3.0) * mix(float3(1.0), float3(0.86, 0.96, 1.2), saturate(coming));
    float bright = 0.7 + 2.3 * pow(1.0 - out, 3.0);
    float d = distance(float2(in.at.x, u.size.y * u.scale - in.at.y) / u.scale, u.middle), edge = u.pass <= 0.0 ? saturate((d - u.hole * BLACK) * u.scale + 0.5) : 1.0;
    return float4(c * thick * bright * 1.35, saturate(thick * 1.25)) * edge;
}

// MARK: Space

struct Full { float4 at [[position]]; float2 uv; };
vertex Full fullVertex(uint v [[vertex_id]]) {
    float2 q = float2((v << 1) & 2, v & 2);
    Full o;
    o.at = float4(q * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(q.x, 1.0 - q.y);
    return o;
}

static float3 feed(texture2d<float> diet, constant U &u) {
    float3 food = diet.sample(flat_, float2(u.fed / (128.0 * 0.35), 0.5)).rgb;
    return food / max(max(food.r, max(food.g, food.b)), 0.05);
}

/// The photon ring.
fragment float4 ringFragment(Full in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> diet [[texture(0)]]) {
    float2 q = float2(in.uv.x, 1.0 - in.uv.y) * u.size - u.middle;
    float d = max(length(q), 0.01), side = 1.0 - 0.55 * dot(q / d, float2(cos(u.roll), sin(u.roll)));
    float r = u.hole * BLACK, off = d - r * 1.012, line = exp(-pow(off / (0.6 + r * 0.007), 2.0)), halo = exp(-max(off, 0.0) / (r * 0.07 + 0.5)) * step(r, d);
    float3 c = mix(float3(1.0, 0.8, 0.6), feed(diet, u), 0.2);
    // It fades behind the front of the disc.
    side *= mix(1.0, smoothstep(-0.18, 0.25, turn(q, -u.roll).y / r), smoothstep(0.0, 0.25, u.glow));
    return float4(c * side * (line * 2.1 + halo * 0.3) * (0.2 + 0.8 * u.glow) * smoothstep(0.0, 8.0, u.hole), 0.0);
}

kernel void bright(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], uint2 at [[thread_position_in_grid]]) {
    float2 uv = (float2(at) + 0.5) / float2(to.get_width(), to.get_height()), step = 0.25 / float2(to.get_width(), to.get_height());
    float3 c = 0.0;
    for (int k = 0; k < 4; k++) c += max(from.sample(flat_, uv + step * float2(k & 1 ? 1.0 : -1.0, k & 2 ? 1.0 : -1.0)).rgb - 1.05, 0.0);
    to.write(float4(min(c * 0.25, 6.0), 1.0), at);
}

fragment float4 holeFragment(Full in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> scene [[texture(0)]], texture2d<float> near [[texture(1)]],
                             texture2d<float> wide [[texture(2)]], texture2d<float> picture [[texture(3)]], texture2d<float> after [[texture(4)]]) {
    float2 q = float2(in.uv.x, 1.0 - in.uv.y) * u.size - u.middle;
    float d = max(length(q), 1.0), shift = 0.0, swell = 0.0;
    for (int k = 0; k < 2; k++) {   // ripples through space
        float2 w = k == 0 ? u.waves.xy : u.waves.zw;
        float age = u.clock - w.x, x = d - age * 760.0;
        if (age <= 0.0 || age >= 2.4) continue;
        float tall = w.y * exp(-x * x / 9000.0) * exp(-age * 1.1) * smoothstep(0.0, 60.0, d);
        shift += tall * sin(x / 26.0);
        swell += tall * cos(x / 26.0);
    }
    float2 from = q - q / d * shift, uv = uvOf(u.middle + from, u);
    float3 c = scene.sample(flat_, uv).rgb;
    d = max(length(from), 1.0);
    c *= 1.0 + 0.011 * swell;   // makes ripples visible on blank windows
    float outside = mix(0.05, 1.0, smoothstep(u.hole * BLACK * 0.75, u.hole * BLACK * 1.03, d));   // the inside stays black
    c += (near.sample(flat_, uv).rgb * 0.55 + wide.sample(flat_, uv).rgb * 0.75) * smoothstep(0.0, 0.05, u.glow) * outside;
    // Highlights roll off to white,
    float over = max(c.r, max(c.g, c.b));
    if (over > 1.0) {   // through gold rather than pink
        float much = 1.0 - exp(-(over - 1.0) * 0.4);
        c = mix(mix(c / over, saturate(c), 0.6 * much), float3(1.0, 0.98, 0.94), 0.75 * much * much);
    }
    c += (hash(in.at.xy) - 0.5) / 255.0 * u.dark;   // dithering against banding
    c = mix(c, picture.sample(flat_, in.uv).rgb, u.same * (u.back > 0.0 ? 0.0 : 1.0));
    c = mix(c, after.sample(flat_, in.uv).rgb, u.back);
    return float4(c, 1.0);
}
"""
