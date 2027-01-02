import AppKit
import SwiftUI

/// The colours of texts on the screens of the comparison (design 10.2, Л-8). The secondary colour of the system has
/// less than 4.5 : 1 against a light window.
extension ShapeStyle where Self == Color {
    /// Explanations: quieter than the rest, and still easy to read.
    static var compareQuiet: Color { Color.primary.opacity(0.78) }
    /// What can be pressed and looks like a link.
    static var compareLink: Color { Color(nsColor: CompareColors.link) }
}

enum CompareColors {
    /// That of the system, a little darker on light grey.
    static let link = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var color = NSColor.linkColor
        appearance.performAsCurrentDrawingAppearance {
            color = (isDark ? NSColor.linkColor : NSColor.linkColor.blended(withFraction: 0.15, of: .black)) ?? color
        }
        return color
    }
}
