let paperShader = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float4x4 turn;
    float2 size; uint frame; float part;
    float4 at, from;
    float4 can;
    float scale, same, back, eye;
    float creased, paper, tight, there;
    float trash, printed, filled;           // how much of the collage shows: over the desktop, and where there was nothing
    float3 core;                            // the middle of the finished ball in the film
};
constant uint WIDE = 121, HIGH = 79, COUNT = WIDE * HIGH;
constant float3 LIGHT = float3(-0.42, 0.53, 0.74);
constexpr sampler smooth_(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
constexpr sampler flat_(filter::linear, address::clamp_to_edge);

static float2 hash2(float2 p) { return fract(sin(float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3)))) * 43758.5453); }

// MARK: The sheet

struct Sheet { float4 at [[position]]; float3 place, normal; float2 home; float worn; float3 way; };

static float4 corner(uint i, constant U &u, const device float4 *film) {
    return mix(film[u.frame * COUNT + i], film[(u.frame + 1) * COUNT + i], u.part);
}
static float3 placed(float3 p, constant U &u) { return (u.turn * float4(p - u.from.xyz, 0.0)).xyz * u.tight + u.at.xyz; }

vertex Sheet sheetVertex(uint i [[vertex_id]], constant U &u [[buffer(0)]], const device float4 *film [[buffer(1)]]) {
    uint x = i % WIDE, y = i / WIDE;
    float4 p = corner(i, u, film);
    float3 along = corner(x + 1 < WIDE ? i + 1 : i, u, film).xyz - corner(x > 0 ? i - 1 : i, u, film).xyz;
    float3 up = corner(y + 1 < HIGH ? i + WIDE : i, u, film).xyz - corner(y > 0 ? i - WIDE : i, u, film).xyz;
    Sheet o;
    o.place = placed(p.xyz, u);
    o.normal = (u.turn * float4(cross(along, up), 0.0)).xyz;
    o.home = film[i].xy;
    o.worn = p.w;
    o.way = u.filled > 0.0 ? film[169 * COUNT + i].xyz - u.core : 0.0;
    float w = u.eye - o.place.z;
    o.at = float4(o.place.xy / (u.size * 0.5) * u.eye, (0.95 - o.place.z / 1600.0) * w, w);
    return o;
}

/// Position in the light's view.
static float3 lit(float3 p) {
    float3 x = normalize(cross(float3(0, 1, 0), LIGHT)), y = cross(LIGHT, x);
    return float3(dot(p, x) / 1100.0, dot(p, y) / 1100.0, 0.5 - dot(p, LIGHT) / 2400.0);
}
vertex float4 shadowVertex(uint i [[vertex_id]], constant U &u [[buffer(0)]], const device float4 *film [[buffer(1)]]) {
    return float4(lit(placed(corner(i, u, film).xyz, u)), 1.0);
}

/// How much light gets here. Shadows soften with distance from what casts them.
static float open(float3 p, float2 pixel, float least, depth2d<float> shade) {
    float3 q = lit(p);
    float2 uv = float2(q.x, -q.y) * 0.5 + 0.5;
    float turn = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) * 6.2831853, z = q.z - 0.0018;
    float before = 0.0, number = 0.0;
    for (int k = 0; k < 6; k++) {
        float a = turn + float(k) * 2.39996, r = sqrt((float(k) + 0.5) / 6.0) * 0.022, d = shade.sample(flat_, uv + float2(cos(a), sin(a)) * r);
        if (d < z) { before += d; number += 1.0; }
    }
    if (number < 0.5) return 1.0;
    float wide = clamp((z - before / number) * 2400.0 / 2200.0 * 0.22, least, 0.03), sum = 0.0;
    for (int k = 0; k < 14; k++) {
        float a = turn + float(k) * 2.39996, r = sqrt((float(k) + 0.5) / 14.0) * wide;
        sum += shade.sample(flat_, uv + float2(cos(a), sin(a)) * r) < z ? 0.0 : 1.0;
    }
    return sum / 14.0;
}

/// Random values on a triangular lattice, joined by flat planes, so what it bends stays straight between kinks.
static float2 uneven(float2 p, float seed) {
    float2 q = p + (p.x + p.y) * 0.36603, i = floor(q), f = q - i, e = f.x > f.y ? float2(1, 0) : float2(0, 1);
    float most = max(f.x, f.y), least = min(f.x, f.y);
    return (hash2(i + seed) * (1.0 - most) + hash2(i + e + seed) * (most - least) + hash2(i + 1.0 + seed) * least) * 2.0 - 1.0;
}

/// `line`: normal and offset; `warp`: how far the sheet has slipped before this fold; `high`, `wide`: of the ridge it leaves.
struct Fold { float3 line; float warp, high, wide; };

/// Height of the flattened sheet, after folding it over and over. x: height, y: how sharp the nearest crease is.
static float2 relief(float2 at, const device Fold *folds, uint count) {
    float2 p = at;
    float h = 0.0, crack = 0.0;
    for (uint k = 0; k < count; k++) {
        Fold f = folds[k];
        p += uneven(at / 150.0, float(k) * 7.3) * f.warp;
        float d = dot(p, f.line.xy) - f.line.z, far = sqrt(d * d + 0.4);
        float2 a = hash2(float2(float(k), 3.0)) * 6.2832, b = hash2(float2(float(k), 8.0)) * 6.2832;
        float some = 0.6 * sin(dot(at, float2(cos(a.x), sin(a.x))) / 105.0 + b.x) + 0.4 * sin(dot(at, float2(cos(a.y), sin(a.y))) / 58.0 + b.y);   // sharper in places
        h += f.high * some * (0.42 * f.wide * (1.0 - exp(-far / f.wide)) + 4.5 * (1.0 - exp(-far / 6.0)));     // nearly flat, but steep beside the crease
        crack = max(crack, (1.0 - smoothstep(0.3, 1.1, abs(d))) * smoothstep(0.25, 0.8, abs(some) * f.high * 3.0));
        p -= 2.0 * max(d, 0.0) * f.line.xy;
    }
    return float2(h, crack);
}

/// The creases, computed once: the lean of the paper, where ink has cracked off, and the height.
kernel void crease(texture2d<float, access::write> to [[texture(0)]], const device Fold *folds [[buffer(0)]], constant uint &count [[buffer(1)]],
                   constant float &scale [[buffer(2)]], uint2 at [[thread_position_in_grid]]) {
    float2 p = (float2(at) + 0.5) / scale, e = float2(0.5 / scale, 0.0);
    float2 here = relief(p, folds, count);
    float2 slope = float2(relief(p + e.xy, folds, count).x - relief(p - e.xy, folds, count).x, relief(p + e.yx, folds, count).x - relief(p - e.yx, folds, count).x) * scale;
    // Ink comes off in specks along a crease.
    float speck = hash2(floor(p * 1.3)).x * 0.6 + hash2(floor(p / 3.0) + 9.0).x * 0.6;
    to.write(float4(-slope.x, slope.y, here.y * smoothstep(0.25, 0.75, speck), here.x), at);
}

fragment float4 sheetFragment(Sheet in [[stage_in]], bool front [[front_facing]], constant U &u [[buffer(0)]],
                              texture2d<float> cut [[texture(0)]], depth2d<float> shade [[texture(1)]], texture2d<float> creases [[texture(4)]],
                              texturecube<float> collage [[texture(7)]]) {
    float2 uv = float2(in.home.x, -in.home.y) / u.size + 0.5;
    float worn = u.creased * (0.5 + 0.5 * in.worn);
    float4 fold = creases.sample(smooth_, uv) * worn;
    float4 print = cut.sample(smooth_, uv + fold.w * float2(0.10, 0.14) / u.size);    // lines of text kink where the paper does
    float solid = max(print.a, u.paper);   // transparent at first
    if (solid < 0.02) discard_fragment();
    float3 blank = float3(0.95, 0.94, 0.915), other = blank;
    if (u.filled > 0.0) {   // never bare paper: the empty parts and the back already carry the finished ball's print
        float4 facet = creases.sample(smooth_, uv);
        float3 way = normalize(in.way) + 0.04 * float3(facet.xy, facet.x - facet.y);      // folds break up the print
        float4 on = collage.sample(smooth_, way);
        other = mix(blank, on.rgb + blank * (1.0 - on.a), u.filled);
    }
    float3 ink = print.rgb + other * (1.0 - print.a);
    float3 n = normalize(in.normal) * (front ? 1.0 : -1.0);
    float3 lean = float3(fold.xy, 0.0);
    n = normalize(n + lean - n * dot(n, lean));
    // The desktop changes over from the edges in, as the sheet is crushed, along jagged folds.
    float inward = 1.0 - length(in.home / u.size) * 1.42, late = 0.94 * saturate(0.12 + 0.72 * inward + 0.16 * uneven(in.home / 75.0, 5.0).x);
    float now = smoothstep(late, late + 0.06, u.printed);
    float3 c = mix(front ? ink : mix(ink, other, u.filled), other, now);
    c = mix(c, blank, fold.z * mix(0.38, 0.25, now));   // ink cracks off along the creases
    float toward = max(dot(n, LIGHT), 0.0) / LIGHT.z, sky = 0.5 + 0.5 * n.z;
    float sun = mix(1.0, open(in.place + n * 5.0, in.at.xy, 0.003, shade), u.paper);
    float deep = mix(1.0, smoothstep(0.35, 0.98, distance(in.place, u.at.xyz) / u.from.w), 0.65 * u.at.w);
    c *= mix(1.0, 0.9, u.creased);   // headroom for lit areas
    float3 sheen = u.creased * 0.05 * sun * smoothstep(0.98, 1.3, toward);       // or creases wouldn't show on black
    return float4((c * (0.40 * sky + 0.60 * min(toward, 1.2) * sun) + sheen) * deep, 1.0) * solid;
}

/// See `Collage`.
struct Print { float4 from; float3 middle; float2 half_; float turn, detail; };
kernel void collage(const device Print *prints [[buffer(0)]], constant uint &count [[buffer(1)]], texture2d<float> cut [[texture(0)]],
                    texturecube<float, access::write> to [[texture(1)]], uint3 at [[thread_position_in_grid]]) {
    float2 q = (float2(at.xy) + 0.5) / float(to.get_width()) * 2.0 - 1.0;
    float3 d = at.z == 0 ? float3(1, -q.y, -q.x) : at.z == 1 ? float3(-1, -q.y, q.x) : at.z == 2 ? float3(q.x, 1, q.y)
        : at.z == 3 ? float3(q.x, -1, -q.y) : at.z == 4 ? float3(q.x, -q.y, 1) : float3(-q.x, -q.y, -1);
    d = normalize(d);
    float4 sum = 0.0;
    for (uint i = 0; i < count && sum.a < 0.99; i++) {
        Print k = prints[i];
        float3 x = normalize(cross(float3(0, 1, 0), k.middle)), y = cross(k.middle, x), a = x * cos(k.turn) + y * sin(k.turn), b = y * cos(k.turn) - x * sin(k.turn);
        float2 p = float2(atan2(dot(d, a), dot(d, k.middle)), asin(clamp(dot(d, b), -1.0, 1.0))) / k.half_;
        if (any(abs(p) > 1.0)) continue;
        sum += cut.sample(smooth_, k.from.xy + k.from.zw * float2(p.x + 1.0, 1.0 - p.y) * 0.5, level(k.detail)) * (1.0 - sum.a);
    }
    to.write(sum, at.xy, at.z);
}

// MARK: The wallpaper and the can

struct Full { float4 at [[position]]; float2 uv; };
vertex Full fullVertex(uint v [[vertex_id]]) {
    float2 q = float2((v << 1) & 2, v & 2);
    Full o;
    o.at = float4(q * 2.0 - 1.0, 1.0, 1.0);
    o.uv = float2(q.x, 1.0 - q.y);
    return o;
}

fragment float4 deskFragment(Full in [[stage_in]], constant U &u [[buffer(0)]], depth2d<float> shade [[texture(1)]], texture2d<float> wallpaper [[texture(5)]]) {
    float3 p = float3((in.uv.x - 0.5) * u.size.x, (0.5 - in.uv.y) * u.size.y, 0.0);
    float sun = open(p, in.at.xy, 0.0035, shade);
    float3 off = u.at.xyz - p;
    float d = length(off), sky = 1.0 - u.at.w * min(0.75, 1.1 * u.from.w * u.from.w * max(off.z, 0.0) / (d * d * d));
    float4 wall = wallpaper.sample(flat_, in.uv);
    return float4(wall.rgb * mix(wall.a, 0.42 * sky + 0.58 * sun, u.paper), 1.0);   // the paper's shadow takes over from the windows'
}

struct Bin { float4 at [[position]]; float2 uv; };
vertex Bin canVertex(uint v [[vertex_id]], constant U &u [[buffer(0)]], constant uint &part [[buffer(2)]]) {
    Bin o;
    float2 q = float2(v & 1, v >> 1), p = (q - 0.5) * u.trash;
    p = u.can.xy + float2(p.x * cos(u.can.z) - p.y * sin(u.can.z), p.x * sin(u.can.z) + p.y * cos(u.can.z));
    if (part == 0) p += float2(0.057, -0.044) * u.trash;
    o.at = float4(p / (u.size * 0.5) * u.eye / (u.eye - u.can.w), 0.0, 1.0);
    o.uv = float2(q.x, 1.0 - q.y);
    return o;
}
/// Parts: 0 its shadow, 1 the inside, 2 the front.
fragment float4 canFragment(Bin in [[stage_in]], constant U &u [[buffer(0)]], constant uint &part [[buffer(2)]], texture2d<float> trash [[texture(6)]]) {
    if (part == 0) return float4(0.0, 0.0, 0.0, trash.sample(smooth_, in.uv, level(5.0)).a * 0.42) * u.there;
    float2 q = abs(in.uv - float2(0.5, 0.177)) / float2(0.344, 0.049);
    float round = pow(pow(q.x, 2.6) + pow(q.y, 2.6), 1.0 / 2.6);   // the opening
    float front = in.uv.y > 0.177 ? smoothstep(-0.5, 0.5, (round - 1.0) / max(fwidth(round), 1e-4)) : 0.0;
    return trash.sample(smooth_, in.uv) * u.there * (part == 2 ? front : 1.0 - front);
}

/// At the start and end, the screen itself.
fragment float4 endFragment(Full in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> picture [[texture(2)]], texture2d<float> after [[texture(3)]]) {
    return u.back > 0.0 ? float4(after.sample(flat_, in.uv).rgb, 1.0) * u.back : float4(picture.sample(flat_, in.uv).rgb, 1.0) * u.same;
}
"""
