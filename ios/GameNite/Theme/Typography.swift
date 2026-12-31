import CoreText
import SwiftUI
import UIKit

/// Game Nite type: Sora for display (headings, numbers, buttons), Manrope for text.
/// Both are bundled variable fonts (OFL); weights are set on the font's `wght` axis.
enum GNType {
    enum Face: String {
        case display = "Sora"
        case text = "Manrope"
    }

    private static let weightAxis = 0x7767_6874 // 'wght'

    static func numeric(_ weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight: 200
        case .thin: 200
        case .light: 300
        case .regular: 400
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        case .heavy, .black: 800
        default: 400
        }
    }

    /// A UIFont at an exact weight, falling back to the system font if the
    /// bundled font isn't available.
    static func uiFont(_ face: Face, size: CGFloat, weight: Font.Weight) -> UIFont {
        let w = numeric(weight)
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: face.rawValue,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: w],
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        if font.familyName == face.rawValue { return font }
        return .systemFont(ofSize: size, weight: UIFont.Weight(rawValue: (w - 400) / 500))
    }

    static func isAvailable(_ face: Face) -> Bool {
        UIFont.fontNames(forFamilyName: face.rawValue).isEmpty == false
    }

    /// Point size and default weight for each text style (Apple's defaults),
    /// scaled for the person's Dynamic Type setting.
    static func metrics(_ style: Font.TextStyle) -> (size: CGFloat, weight: Font.Weight, ui: UIFont.TextStyle) {
        switch style {
        case .largeTitle: (34, .bold, .largeTitle)
        case .title: (28, .bold, .title1)
        case .title2: (22, .bold, .title2)
        case .title3: (20, .semibold, .title3)
        case .headline: (17, .bold, .headline)
        case .callout: (16, .regular, .callout)
        case .subheadline: (15, .regular, .subheadline)
        case .footnote: (13, .regular, .footnote)
        case .caption: (12, .medium, .caption1)
        case .caption2: (11, .medium, .caption2)
        default: (17, .regular, .body)
        }
    }
}

extension Font {
    /// Words drawn inside a picture, which has no room to grow: scales a little, then stops.
    static func picture(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        let scaled = min(UIFontMetrics(forTextStyle: .body).scaledValue(for: size), size * 1.35)
        return Font(GNType.uiFont(.text, size: scaled, weight: weight))
    }

    /// Sora: headings, big numbers, buttons. Scales with Dynamic Type, up to `most` points if given.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold, relativeTo style: UIFont.TextStyle = .body,
                        most: CGFloat = .infinity) -> Font {
        let scaled = min(UIFontMetrics(forTextStyle: style).scaledValue(for: size), most)
        return Font(GNType.uiFont(.display, size: scaled, weight: weight))
    }

    /// Manrope at an exact size. Scales with Dynamic Type.
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: UIFont.TextStyle = .body) -> Font {
        let scaled = UIFontMetrics(forTextStyle: style).scaledValue(for: size)
        return Font(GNType.uiFont(.text, size: scaled, weight: weight))
    }

    /// Manrope for a standard text style (headline uses Sora).
    static func gn(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        let m = GNType.metrics(style)
        let face: GNType.Face = [.largeTitle, .title, .title2, .title3, .headline].contains(style) ? .display : .text
        let scaled = UIFontMetrics(forTextStyle: m.ui).scaledValue(for: m.size)
        return Font(GNType.uiFont(face, size: scaled, weight: weight ?? m.weight))
    }
}
