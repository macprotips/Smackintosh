import AppKit

/// What a drop looks like.
enum Style: String, CaseIterable {
    case `break`, hole, melt, paper, pixels   // in the menu's order: Break, then alphabetical

    var title: String {
        switch self {
        case .break: "Break"
        case .melt: "Melt"
        case .hole: "Black Hole"
        case .paper: "Paper"
        case .pixels: "Pixels"
        }
    }

    /// Compiles the shaders; false if they can't run here. Break doesn't need any.
    var works: Bool {
        switch self {
        case .break: true
        case .melt: Cutout.works && Liquid.Pipelines.shared != nil
        case .hole: Cutout.works && Hole.Pipelines.shared != nil
        case .paper: Cutout.works && Paper.Pipelines.shared != nil
        case .pixels: Cutout.works && Pixels.Pipelines.shared != nil
        }
    }

    func painter(_ still: Still, notch: CGRect?) throws -> any Painter {
        guard works else { throw StyleFailure.graphics(self) }
        let painter: (any Painter)? = switch self {
        case .break: nil
        case .melt: try Liquid(still, notch: notch)
        case .hole: Hole(still)
        case .paper: Paper(still)
        case .pixels: Pixels(still)
        }
        guard let painter else { throw StyleFailure.memory(self) }
        return painter
    }
}

/// Why Break ran instead of the chosen style.
enum StyleFailure: LocalizedError {
    case nothingToMelt, graphics(Style), memory(Style)

    var errorDescription: String? {
        switch self {
        case .nothingToMelt: "Break ran instead of Melt"
        case .graphics(let style), .memory(let style): "Break ran instead of \(style.title)"
        }
    }
    var recoverySuggestion: String? {
        switch self {
        case .nothingToMelt: "There was nothing on the screen to melt. Open a window, then choose Launch Now again."
        case .graphics(let style): "\(style.title) can’t run on this Mac’s graphics. Pick another style in the menu."
        case .memory(let style): "\(style.title) couldn’t start, probably because memory is low. Quit a few apps, then choose Launch Now again."
        }
    }
}
