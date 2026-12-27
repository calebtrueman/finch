// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The Mac's system colours, light and dark, as they are and with raised contrast.

struct _FinchSystemColorDefinition: SystemColorDefinition {
    static func value(for type: SystemColorType, environment: EnvironmentValues) -> Color.Resolved {
        let dark = environment.colorScheme == .dark, raised = environment.colorSchemeContrast == .increased
        func pick(_ light: Int, _ lightRaised: Int, _ night: Int, _ nightRaised: Int) -> Color.Resolved {
            let rgb = dark ? (raised ? nightRaised : night) : (raised ? lightRaised : light)
            return Color.Resolved(red: Float(rgb >> 16) / 255, green: Float(rgb >> 8 & 255) / 255, blue: Float(rgb & 255) / 255, opacity: 1)
        }
        // black, or white in the dark
        func ink(_ light: Float, _ lightRaised: Float, _ night: Float, _ nightRaised: Float) -> Color.Resolved {
            let v: Float = dark ? 1 : 0
            return Color.Resolved(linearRed: v, linearGreen: v, linearBlue: v,
                                  opacity: (dark ? (raised ? nightRaised : night) : (raised ? lightRaised : light)) / 255)
        }
        return switch type {
        case .red: pick(0xFF383C, 0xE9152D, 0xFF4245, 0xFF6165)
        case .orange: pick(0xFF8D28, 0xC55300, 0xFF9230, 0xFFA056)
        case .yellow: pick(0xFFCC00, 0xA16A00, 0xFFD600, 0xFEDF43)
        case .green: pick(0x34C759, 0x008932, 0x30D158, 0x4AD968)
        case .teal: pick(0x00C3D0, 0x008198, 0x00D2E0, 0x3BDDEC)
        case .mint: pick(0x00C8B3, 0x008575, 0x00DAC3, 0x54DFCB)
        case .cyan: pick(0x00C0E8, 0x007EAE, 0x3CD3FE, 0x6DD9FF)
        case .blue: pick(0x0088FF, 0x1E6EF4, 0x0091FF, 0x5CB8FF)
        case .indigo: pick(0x6155F5, 0x564ADE, 0x6D7CFF, 0xA7AAFF)
        case .purple: pick(0xCB30E0, 0xB02FC2, 0xDB34F2, 0xEA8DFF)
        case .pink: pick(0xFF2D55, 0xE7124D, 0xFF375F, 0xFF8AC4)
        case .brown: pick(0xAC7F5E, 0x956D51, 0xB78A66, 0xDBA679)
        case .gray: pick(0x8E8E93, 0x69696E, 0x98989D, 0x98989D)
        case .primary: ink(216, 255, 216, 255)
        case .secondary: ink(127, 193, 140, 178)
        case .tertiary: ink(66, 142, 63, 127)
        case .quaternary: ink(25, 89, 25, 76)
        case .quinary: ink(12, 38, 12, 38)
        case .primaryFill: ink(25, 127, 25, 127)
        case .secondaryFill: ink(20, 38, 20, 38)
        case .tertiaryFill: ink(12, 25, 12, 25)
        case .quaternaryFill: ink(7, 12, 7, 12)
        }
    }
}

/// The `fill` style: each level of it has its own colour.
package struct _FinchFillLevels: ShapeStyle {
    package init() {}

    package func _apply(to shape: inout _ShapeStyle_Shape) {
        let colors: [SystemColorType] = [.primaryFill, .secondaryFill, .tertiaryFill, .quaternaryFill]
        func color(_ level: Int) -> Color { Color(provider: colors[min(max(level, 0), 3)]) }
        switch shape.operation {
        case let .resolveStyle(name, levels):
            for level in levels {
                var one = shape
                one.operation = .resolveStyle(name: name, levels: 0 ..< 1)
                color(level)._apply(to: &one)
                shape.stylePack[name, level] = one.stylePack[name, 0]
            }
            shape.result = .pack(shape.stylePack)
        case let .prepareText(level), let .fallbackColor(level):
            color(level)._apply(to: &shape)
        case .multiLevel:
            shape.result = .bool(true)
        default:
            color(0)._apply(to: &shape)
        }
    }

    package typealias Resolved = Never
}

private struct _FinchSchemeColor: ColorProvider {
    let light: Int
    let dark: Int

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let rgb = environment.colorScheme == .dark ? dark : light
        return Color.Resolved(red: Float(rgb >> 16) / 255, green: Float(rgb >> 8 & 255) / 255, blue: Float(rgb & 255) / 255, opacity: 1)
    }
}

extension Color {
    /// A colour (0xRRGGBB) for each colour scheme.
    package init(light: Int, dark: Int) {
        self.init(provider: _FinchSchemeColor(light: light, dark: dark))
    }
}
