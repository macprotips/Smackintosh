import CoreGraphics

/// A picture of the desktop for the Metal styles. Rects are in points, top-left origin.
struct Still {
    let size: CGSize, scale: CGFloat
    let wallpaper: CGImage
    let picture: CGImage    // everything, with the Dock out
    let after: CGImage      // what to return to: the same, but with a hidden Dock hidden
    let solids: [CGRect]    // windows and the Dock; the rest is found by comparing with the wallpaper
    var icons: [CGRect] = []   // the visible ones
    var docked: [(frame: CGRect, image: CGImage)] = []   // the Dock's icons, lifted off it
    var glass: (frame: CGRect, image: CGImage)?   // what's left of the Dock; see-through. The first solid is its whole box
}
