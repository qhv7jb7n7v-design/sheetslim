import AppKit
import SwiftUI
import Testing

@testable import XLApp

/// Texts on the screens of the comparison are easy to read: 4.5 : 1 at least (design 10.2, Л-8).
@MainActor @Suite struct CompareColorTests {
    private struct Shade {
        var red, green, blue, alpha: Double

        init?(_ color: NSColor) {
            guard let color = color.usingColorSpace(.sRGB) else { return nil }
            (red, green, blue) = (color.redComponent, color.greenComponent, color.blueComponent)
            alpha = color.alphaComponent
        }

        func over(_ back: Shade) -> Shade {
            var shade = self
            shade.red = red * alpha + back.red * (1 - alpha)
            shade.green = green * alpha + back.green * (1 - alpha)
            shade.blue = blue * alpha + back.blue * (1 - alpha)
            shade.alpha = 1
            return shade
        }

        var light: Double {
            func linear(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(_ other: Shade) -> Double {
            (max(light, other.light) + 0.05) / (min(light, other.light) + 0.05)
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func contrast(name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        var found: [String: Double] = [:]
        appearance.performAsCurrentDrawingAppearance {
            guard let window = Shade(.windowBackgroundColor),
                let card = Shade(NSColor.labelColor.withAlphaComponent(0.05))?.over(window)
            else { return }
            for (title, color) in [("quiet", NSColor(Color.compareQuiet)), ("link", NSColor(Color.compareLink))] {
                for (place, back) in [("window", window), ("card", card)] {
                    found[title + " " + place] = Shade(color)?.over(back).contrast(back)
                }
            }
        }
        #expect(found.count == 4 && found.values.allSatisfy { $0 >= 4.5 }, "\(found)")
        print("contrast, \(name.rawValue): \(found)")
    }
}
