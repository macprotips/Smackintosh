import AppKit
import SpriteKit

/// Icons and windows.
extension CollapseScene {
    func buildIcons() {
        for icon in desktop.icons {
            let node = sprite(icon.image, icon.frame, z: 1)
            // Picture and name are separate boxes, so pieces can wedge under a wide name.
            let boxes = icon.solids.map { r in
                SKPhysicsBody(rectangleOf: r.size, center: CGPoint(x: r.midX - icon.frame.midX, y: icon.frame.midY - r.midY))
            }
            let body = boxes.isEmpty ? SKPhysicsBody(rectangleOf: icon.frame.size) : SKPhysicsBody(bodies: boxes)
            tune(body, Category.piece, hits: Category.solid)
            node.physicsBody = body
            elements[node] = icon.element
            icons.append(node)
        }
    }

    /// Which windows join the pile, and where each is thrown first. Front windows are laid out in rows above the
    /// icons; those that don't fit return nil.
    private func spots() -> [CGPoint?] {
        let frames = desktop.windows.map { flip($0.frame) }
        let top = size.height - (desktop.menuBar?.height ?? 0) - 8, tallest = size.height * 0.56
        var rows: [(height: CGFloat, width: CGFloat, items: [Int])] = []
        for (i, f) in frames.enumerated() where f.width * f.height < size.width * size.height * 0.3 {
            let width = f.width + 8, height = f.height + 24
            if let row = rows.firstIndex(where: { $0.height >= height && $0.width + width <= size.width }) {
                rows[row].width += width
                rows[row].items.append(i)
            } else if rows.reduce(height, { $0 + $1.height }) <= tallest, width <= size.width {
                rows.append((height, width, [i]))
            }
        }
        // High windows go to high rows, left ones to the left.
        func middle(_ items: [Int]) -> CGFloat { items.reduce(0) { $0 + frames[$1].midY } / CGFloat(items.count) }
        var result = [CGPoint?](repeating: nil, count: frames.count), y = top
        for row in rows.sorted(by: { middle($0.items) > middle($1.items) }) {
            let items = row.items.sorted { frames[$0].midX < frames[$1].midX }
            let gap = (size.width - items.reduce(0) { $0 + frames[$1].width }) / CGFloat(items.count + 1)
            var x = gap
            for i in items {
                result[i] = CGPoint(x: x + frames[i].width / 2, y: y - row.height / 2)
                x += frames[i].width + gap
            }
            y -= row.height
        }
        return result
    }

    func buildWindows() {
        for (i, (window, spot)) in zip(desktop.windows, spots()).enumerated() {
            let node = sprite(window.image, window.frame, z: 9 - CGFloat(i) * 0.1)
            if let (image, corner) = window.shadowed {   // drawn by a child, so the node stays the size of the window
                let size = CGSize(width: CGFloat(image.width) / desktop.scale, height: CGFloat(image.height) / desktop.scale)
                let look = SKSpriteNode(texture: SKTexture(cgImage: image), size: size)
                look.position = CGPoint(x: size.width / 2 - corner.x - window.frame.width / 2, y: window.frame.height / 2 + corner.y - size.height / 2)
                node.texture = nil
                node.color = .clear
                node.addChild(look)
            }

            let body = SKPhysicsBody(rectangleOf: window.frame.size)
            tune(body, Category.window, hits: 0)   // leaving windows pass through everything
            body.linearDamping = 0
            node.physicsBody = body
            copies[window.id] = node
            if let spot {
                body.density = 0.15   // light, or they'd crush the icons
                kept.append(node)
                spotFor[node] = spot
            } else {
                windows.append(node)
                leaving.append(window)
            }
        }
    }
}
