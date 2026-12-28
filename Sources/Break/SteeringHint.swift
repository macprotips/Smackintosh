import AppKit
import SpriteKit

/// An animated glyph instead of text.
extension CollapseScene {
    func show(_ steering: Steering) {
        let plate = Self.glyph(steering, scale: desktop.scale)
        plate.position = CGPoint(x: size.width / 2, y: size.height * 0.68)
        plate.zPosition = 40
        plate.name = "hint"
        addChild(plate)
    }

    /// The steering hint: a rocking laptop with a ball rolling inside, or a pointer with a ball rolling after it.
    static func glyph(_ steering: Steering, scale: CGFloat) -> SKNode {
        let plate = SKShapeNode(rectOf: CGSize(width: 200, height: 148), cornerRadius: 32)
        plate.fillColor = NSColor(white: 0.08, alpha: 0.74)
        plate.strokeColor = NSColor(white: 1, alpha: 0.16)
        plate.alpha = 0

        let area = CGSize(width: 150, height: 100)
        guard let picture = render(area, scale: scale, { draw(steering, in: $0, area) }) else { return plate }
        let glyph = SKSpriteNode(texture: SKTexture(cgImage: picture), size: area)
        glyph.zPosition = 1
        plate.addChild(glyph)
        let round = CGSize(width: 16, height: 16)
        guard let dot = render(round, scale: scale, { $0.setFillColor(.white); $0.fillEllipse(in: CGRect(x: 1, y: 1, width: 14, height: 14)) }) else { return plate }
        let ball = SKSpriteNode(texture: SKTexture(cgImage: dot), size: round)
        ball.zPosition = 1
        (steering == .tilt ? glyph : plate).addChild(ball)

        let length = 3.8
        glyph.run(.customAction(withDuration: length) { node, t in
            let phase = Double(t) / length * 2 * .pi * 2   // twice each way
            let ease = min(1, min(Double(t), length - Double(t)) / 0.4)
            if steering == .tilt {
                node.zRotation = -0.24 * sin(phase) * ease
                ball.position = CGPoint(x: 40 * sin(phase - 0.55) * ease, y: -19)
            } else {
                node.position = CGPoint(x: 52 * sin(phase) * ease, y: 14)
                ball.position = CGPoint(x: 52 * sin(phase - 0.7) * ease, y: -38)
            }
        })
        plate.run(.sequence([.fadeIn(withDuration: 0.3), .wait(forDuration: length - 0.6), .fadeOut(withDuration: 0.4), .removeFromParent()]))
        return plate
    }

    static func draw(_ steering: Steering, in c: CGContext, _ area: CGSize) {
        c.translateBy(x: area.width / 2, y: area.height / 2)
        c.setLineCap(.round); c.setLineJoin(.round)
        c.setStrokeColor(.white); c.setFillColor(.white)
        if steering == .pointer {
            c.scaleBy(x: 2.6, y: 2.6)
            c.addLines(between: [(-6, 10), (-6, -7), (-2, -3.4), (0.8, -9.6), (3.6, -8.4), (0.9, -2.3), (6, -2.3)].map { CGPoint(x: $0.0, y: $0.1) })
            c.closePath(); c.fillPath()
            return
        }
        c.setLineWidth(4)
        c.move(to: CGPoint(x: -50, y: -26))   // the lid, standing on the base
        c.addArc(tangent1End: CGPoint(x: -50, y: 42), tangent2End: CGPoint(x: 50, y: 42), radius: 9)
        c.addArc(tangent1End: CGPoint(x: 50, y: 42), tangent2End: CGPoint(x: 50, y: -26), radius: 9)
        c.addLine(to: CGPoint(x: 50, y: -26))
        c.strokePath()
        c.move(to: CGPoint(x: -70, y: -26))   // the base, rounded underneath
        c.addLine(to: CGPoint(x: 70, y: -26))
        c.addCurve(to: CGPoint(x: 58, y: -36), control1: CGPoint(x: 70, y: -32), control2: CGPoint(x: 66, y: -36))
        c.addLine(to: CGPoint(x: -58, y: -36))
        c.addCurve(to: CGPoint(x: -70, y: -26), control1: CGPoint(x: -66, y: -36), control2: CGPoint(x: -70, y: -32))
        c.closePath(); c.fillPath()
    }
}
