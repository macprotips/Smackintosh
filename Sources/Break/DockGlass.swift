import AppKit
import CoreImage
import SpriteKit

extension CollapseScene {
    /// Liquid Glass for the Dock pieces: blurred wallpaper bent at the rim, the Dock's tint, a glint that follows
    /// rotation, and the thickness of the glass at broken edges. The front window shows through too.
    /// Limitation: icons passing behind aren't drawn; solid pieces rarely overlap.
    func glassShader() -> SKShader {
        let context = CIContext()
        func soften(_ image: CGImage) -> SKTexture {   // half size is enough once blurred
            let s = CGFloat(image.width) / size.width
            let sharp = CIImage(cgImage: image)
            let soft = sharp.clampedToExtent().applyingGaussianBlur(sigma: 5 * s)
                .transformed(by: CGAffineTransform(scaleX: 1 / s, y: 1 / s))
            let extent = CGRect(origin: .zero, size: size)
            return SKTexture(cgImage: context.createCGImage(soft, from: extent) ?? image)
        }
        let front = Self.render(leaving.isEmpty ? CGSize(width: 1, height: 1) : size, scale: 1) { context in
            context.interpolationQuality = .low
            for window in self.leaving.reversed() { context.draw(window.image, in: self.flip(window.frame)) }
        }
        let shader = SKShader(source: """
        float crackAt(vec4 k, float c) {
            return k.x + k.y * (c - 0.5) + k.z * 4.0 * c * (1.0 - c) + 0.5 * sin(c * 7.0 + k.w) + 0.12 * sin(c * 19.0 + k.w * 1.7) + 0.07 * sin(c * 61.0 + k.w * 3.1);
        }
        void main() {
            vec4 dock = texture2D(u_texture, v_tex_coord);
            vec2 p = (v_tex_coord - 0.5) * a_size;
            bool flat_ = a_size.x > a_size.y;
            float across = flat_ ? p.y : p.x;
            float side = across < 0.0 ? -1.0 : 1.0;
            vec2 normal = flat_ ? vec2(0.0, side) : vec2(side, 0.0);
            float depth = max(min(a_size.x, a_size.y) * 0.5 - abs(across), 0.0);

            // The Dock's own ends are rounded.
            float to = flat_ ? p.x : -p.y, half_ = max(a_size.x, a_size.y) * 0.5;
            float endL = a_left.x < -5000.0 ? to + half_ : 10000.0, endR = a_right.x > 5000.0 ? half_ - to : 10000.0, end = max(min(endL, endR), 0.0);
            vec2 q = vec2(u_round - end, u_round - depth), endways = (endL < endR ? -1.0 : 1.0) * (flat_ ? vec2(1.0, 0.0) : vec2(0.0, -1.0));
            if (q.x > 0.0 && q.y > 0.0) {
                depth = max(u_round - length(q), 0.0);
                normal = normalize(endways * q.x + normal * q.y);
            } else if (u_round > 2.0 && end < depth) {
                depth = end;
                normal = endways;
            }

            float bend = pow(clamp(1.0 - depth / 13.0, 0.0, 1.0), 2.0) * 24.0;
            float c = cos(a_place.z), s = sin(a_place.z);

            // Distance from the nearer broken edge, and the way it faces.
            float wide = min(a_size.x, a_size.y), over = 0.5;
            float along = p.x;
            if (flat_) { over -= p.y / a_size.y; } else { over += p.x / a_size.x; along = -p.y; }
            float slopeL = (crackAt(a_left, over + 0.02) - crackAt(a_left, over - 0.02)) / (0.04 * wide);
            float slopeR = (crackAt(a_right, over + 0.02) - crackAt(a_right, over - 0.02)) / (0.04 * wide);
            float inL = (along - crackAt(a_left, over)) / sqrt(1.0 + slopeL * slopeL);
            float inR = (crackAt(a_right, over) - along) / sqrt(1.0 + slopeR * slopeR);
            bool isLeft = inL < inR;
            float in_ = isLeft ? inL : inR, slope = isLeft ? slopeL : slopeR, seed = isLeft ? a_left.w : a_right.w, sign_ = isLeft ? -1.0 : 1.0;
            vec2 out_ = sign_ * vec2(1.0, -slope) / sqrt(1.0 + slope * slope);   // along, across
            out_ = flat_ ? vec2(out_.x, -out_.y) : vec2(out_.y, -out_.x);
            // The break is slanted, so its face shows on either side along the way.
            float leans = sign_ * sin(over * 3.6 + seed * 2.3);
            float face = 0.8 + 4.2 * smoothstep(-0.3, 1.0, leans);
            float inFace = 1.0 - smoothstep(face - 0.5, face + 0.5, in_);
            float deep = clamp(in_ / face, 0.0, 1.0);

            vec2 seen = p - normal * bend * (1.0 - inFace) - out_ * inFace * (10.0 + 26.0 * (1.0 - deep));
            vec2 at = a_place.xy + vec2(c * seen.x - s * seen.y, s * seen.x + c * seen.y);
            vec2 spot = clamp(at / u_scene, 0.0, 1.0);
            vec2 from = (at - u_fall.xy) / u_scene;
            vec2 inside = step(vec2(0.0), from) * step(from, vec2(1.0));
            vec4 window = texture2D(u_windows, clamp(from, 0.0, 1.0)) * u_fall.z * inside.x * inside.y;
            vec3 behind = texture2D(u_backdrop, spot).rgb * (1.0 - window.a) + window.rgb;

            vec3 tint = dock.a > 0.01 ? dock.rgb / dock.a : vec3(0.0);
            vec3 glass = mix(behind * 1.12 + 0.015, tint, 0.42);
            vec2 facing = vec2(c * normal.x - s * normal.y, s * normal.x + c * normal.y);
            float lit = max(dot(facing, normalize(vec2(-0.35, 1.0))), 0.0);
            float back = max(dot(facing, normalize(vec2(0.35, -1.0))), 0.0);
            float rim = 1.0 - smoothstep(0.4, 1.8, depth);
            float glow = 1.0 - smoothstep(0.0, 9.0, depth);
            glass += rim * (0.08 + 0.42 * lit * lit + 0.20 * back * back) + glow * glow * 0.07 * (lit + 0.5 * back);

            // Ripples in the broken face, lit by its angle.
            vec2 out2 = vec2(c * out_.x - s * out_.y, s * out_.x + c * out_.y);
            float caught = max(dot(out2, normalize(vec2(-0.55, 1.0))), 0.0), under = max(dot(out2, normalize(vec2(0.55, -1.0))), 0.0);
            float ripple = sin(length(vec2(in_ * 1.6, (over - fract(seed)) * wide)) * 0.55 + seed) * sin(over * 4.0 + seed * 1.3);
            vec3 cut = mix(behind, tint, 0.16) * (0.82 + 0.3 * deep + 0.55 * caught) + vec3(0.030, 0.040, 0.042) + 0.13 * caught + 0.05 * under;
            cut += ripple * (0.012 + 0.035 * caught) * smoothstep(1.5, 4.0, face);
            glass = mix(glass, cut, inFace);
            // Highlight along the lip, and a dark line where the face meets the front.
            float glint = 0.5 + 0.5 * sin(over * 9.0 + seed * 2.0) * sin(over * 23.0 + seed);
            glass += (1.0 - smoothstep(0.3, 1.0, in_)) * (0.06 + (0.10 + 0.55 * caught + 0.25 * under) * glint);
            glass += (1.0 - smoothstep(0.0, 0.7, abs(in_ - face - 0.4))) * (0.05 + 0.22 * caught * (1.0 - glint));
            glass *= 1.0 - 0.22 * (1.0 - smoothstep(0.0, 0.9, abs(in_ - face + 0.7))) * smoothstep(1.5, 3.0, face);
            // Partial crack: a bright line with a dark side and a faint slanted face.
            float gone = abs(a_run), begun = a_run < 0.0 ? 1.0 - over : over;
            if (gone > 0.0) {
                float slopeC = (crackAt(a_crack, over + 0.02) - crackAt(a_crack, over - 0.02)) / (0.04 * wide);
                float off = (along - crackAt(a_crack, over)) / sqrt(1.0 + slopeC * slopeC);
                float rest = clamp(1.0 - begun / gone, 0.0, 1.0), on = smoothstep(0.0, 0.12, rest);
                vec2 outC = flat_ ? vec2(1.0, slopeC) : vec2(-slopeC, -1.0);
                vec2 turned = vec2(c * outC.x - s * outC.y, s * outC.x + c * outC.y) / length(outC);
                float shine = abs(dot(turned, normalize(vec2(-0.55, 1.0)))), broken = 0.5 + 0.5 * sin(over * 11.0 + a_crack.w * 2.0) * sin(over * 27.0 + a_crack.w);
                float under2 = 2.0 + 4.0 * rest;   // width of the slanted face
                glass += on * step(0.0, off) * (1.0 - smoothstep(under2 - 1.0, under2, off)) * (0.035 + 0.08 * shine);
                glass *= 1.0 - on * 0.30 * (1.0 - smoothstep(0.2, 1.1, abs(off + 0.7)));
                glass += on * (1.0 - smoothstep(0.15, 0.35 + 0.45 * rest, abs(off))) * (0.16 + 0.5 * shine * broken);
            }
            float here = clamp(in_ * u_scale + 0.5, 0.0, 1.0);
            gl_FragColor = vec4(clamp(glass, 0.0, 1.0), 1.0) * dock.a * here * v_color_mix.a;
        }
        """)
        shader.uniforms = [SKUniform(name: "u_backdrop", texture: soften(desktop.wallpaper)),
                           SKUniform(name: "u_windows", texture: front.map(soften)), fall,
                           SKUniform(name: "u_round", float: Float((desktop.dock.map { AlphaMap($0.slab).corner } ?? 0) / desktop.scale)),
                           SKUniform(name: "u_scale", float: Float(desktop.scale)),
                           SKUniform(name: "u_scene", vectorFloat2: SIMD2(Float(size.width), Float(size.height)))]
        shader.attributes = [SKAttribute(name: "a_size", type: .vectorFloat2), SKAttribute(name: "a_place", type: .vectorFloat3),
                             SKAttribute(name: "a_left", type: .vectorFloat4), SKAttribute(name: "a_right", type: .vectorFloat4),
                             SKAttribute(name: "a_crack", type: .vectorFloat4), SKAttribute(name: "a_run", type: .float)]
        return shader
    }
}
