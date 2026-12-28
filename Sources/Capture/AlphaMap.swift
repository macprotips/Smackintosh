import CoreGraphics

/// Pixels of an image, top-left origin, for finding what's drawn in it.
struct AlphaMap {
    let width, height: Int
    private(set) var rgba: [UInt8]

    init(_ image: CGImage) {
        width = image.width; height = image.height
        rgba = [UInt8](repeating: 0, count: width * height * 4)
        let w = width, h = height
        rgba.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    /// Smallest rect in `area` holding every pixel more opaque than `threshold`.
    func bounds(in area: CGRect, threshold: UInt8) -> CGRect? {
        let r = area.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isEmpty else { return nil }
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) where rgba[(y * width + x) * 4 + 3] > threshold {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Runs of drawn columns with at least `gap` empty ones between them, left to right.
    func glyphs(gap: Int) -> [CGRect] {
        var runs: [ClosedRange<Int>] = []
        for x in 0..<width where (0..<height).contains(where: { rgba[($0 * width + x) * 4 + 3] > 60 }) {
            if let last = runs.last, x - last.upperBound <= gap { runs[runs.count - 1] = last.lowerBound...x } else { runs.append(x...x) }
        }
        return runs.compactMap { bounds(in: CGRect(x: $0.lowerBound, y: 0, width: $0.count, height: height), threshold: 60) }
    }

    /// Part of the image; `keep` picks the pixels.
    func image(_ r: CGRect, keep: (Int, Int) -> Bool) -> CGImage? {
        let w = Int(r.width), h = Int(r.height), x0 = Int(r.minX), y0 = Int(r.minY)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w where keep(x + x0, y + y0) {
                for c in 0..<4 { out[(y * w + x) * 4 + c] = rgba[((y + y0) * width + x + x0) * 4 + c] }
            }
        }
        return out.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    /// Copies one pixel over another, which stays as see-through as it was: rounded corners keep their shape.
    mutating func copy(from a: (Int, Int), to b: (Int, Int)) {
        let i = (a.1 * width + a.0) * 4, j = (b.1 * width + b.0) * 4, from = Int(rgba[i + 3]), left = min(from, Int(rgba[j + 3]))
        for c in 0..<4 { rgba[j + c] = from == 0 ? 0 : UInt8(Int(rgba[i + c]) * left / from) }
    }

    /// Radius of the top left corner in pixels, from how much of the square around it is empty.
    var corner: CGFloat {
        let side = min(width, height) / 2, full = Double(rgba[(height / 2 * width + width / 2) * 4 + 3])
        guard side > 0, full > 0 else { return 0 }
        var empty = 0.0
        for y in 0..<side { for x in 0..<side { empty += max(0, 1 - Double(rgba[(y * width + x) * 4 + 3]) / full) } }
        return min(CGFloat((empty / (1 - .pi / 4)).squareRoot()), CGFloat(side))
    }

    func alike(_ a: (Int, Int), _ b: (Int, Int)) -> Bool {
        let i = (a.1 * width + a.0) * 4, j = (b.1 * width + b.0) * 4
        return (0..<4).allSatisfy { abs(Int(rgba[i + $0]) - Int(rgba[j + $0])) <= 3 }
    }

    /// Whether the solid pixels are bright, i.e. light text.
    var isLight: Bool {
        var sum = 0, count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] > 200 {
            sum += Int(rgba[i]) + Int(rgba[i + 1]) + Int(rgba[i + 2]); count += 3
        }
        return count == 0 || sum / count > 127
    }
}
