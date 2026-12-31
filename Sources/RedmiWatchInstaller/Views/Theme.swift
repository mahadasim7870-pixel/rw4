import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

enum Theme {
    static let accent = Color(hex: 0x0066D6)
    static let accentDeep = Color(hex: 0x0058BA)
    static let tint = Color(hex: 0xE4F0FD)
    static let background = Color(hex: 0xF2F2F7)
    static let text = Color(hex: 0x111114)
    static let secondary = Color(hex: 0x5F5F66)
    static let success = Color(hex: 0x1E7A34)
    static let separator = Color(hex: 0xE5E5EA)
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(configuration.isPressed ? Theme.accentDeep : Theme.accent,
                        in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled ? 1 : 0.5)
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
    }

    func screenTitle() -> some View {
        font(.largeTitle.bold()).foregroundStyle(Theme.text)
    }
}

/// The watch drawing used across the app.
struct WatchArt: View {
    var height: CGFloat

    var body: some View {
        Canvas { context, size in
            let unit = size.height / 100
            func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: Color) {
                let rect = CGRect(x: x * unit, y: y * unit, width: w * unit, height: h * unit)
                context.fill(Path(roundedRect: rect, cornerRadius: r * unit), with: .color(color))
            }
            shape(24, 0, 32, 24, 6, Color(hex: 0xC7C7CC))
            shape(24, 76, 32, 24, 6, Color(hex: 0xC7C7CC))
            shape(68, 34, 4, 14, 2, Color(hex: 0x8E8E93))
            shape(12, 16, 56, 68, 16, Color(hex: 0x1C1C1E))
            shape(18, 22, 44, 56, 11, Theme.accent)
        }
        .frame(width: height * 0.8, height: height)
        .accessibilityHidden(true)
    }
}
