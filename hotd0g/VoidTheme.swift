import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum Theme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }

    static let bg = dyn(0xF2F2F5, 0x08080B)
    static let card = dyn(0xFFFFFF, 0x131318)
    static let cardHi = dyn(0xEAEAEF, 0x1C1C23)
    static let line = dyn(0xD8D8E0, 0x2B2B34)
    static let text = dyn(0x0A0A10, 0xF3F3F6)
    static let dim = dyn(0x6A6A78, 0x8E8E9C)
    static let bad = dyn(0xD6362B, 0xFF6B6B)
    static let ok = dyn(0x0E9F6E, 0x6EE7B7)
    static let posterBlue = Color(UIColor(hex: 0x0A84FF))

    static let accents: [(name: String, color: Color)] = [
        ("Неон", dyn(0x5B3DF5, 0xA796FF)),
        ("Мята", dyn(0x0E8F5F, 0x6EE7B7)),
        ("Лайм", dyn(0x6C8A00, 0xC6F135)),
        ("Коралл", dyn(0xD2452B, 0xFF8A6B)),
        ("Небо", dyn(0x0B6BC9, 0x6DB8FF)),
        ("Роза", dyn(0xC21E73, 0xFF7DB8)),
    ]

    static func accent(_ i: Int) -> Color {
        accents[max(0, min(i, accents.count - 1))].color
    }
}

struct GlassModifier<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background(shape.fill(Theme.card))
            .overlay(shape.stroke(Theme.line, lineWidth: 1))
    }
}

struct CardModifier: ViewModifier {
    var pad: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(pad)
            .modifier(GlassModifier(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
    }
}

extension View {
    func voidCard(pad: CGFloat = 16) -> some View { modifier(CardModifier(pad: pad)) }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct VoidBackground: View {
    var body: some View {
        Theme.bg.ignoresSafeArea()
    }
}

struct PrimaryButton: View {
    let title: String
    var color: Color = Color.accentColor
    var textColor: Color = Theme.bg
    var disabled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(disabled ? Theme.line : color))
                .foregroundColor(disabled ? Theme.dim : textColor)
        }
        .buttonStyle(PressScale())
        .disabled(disabled)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .kerning(1.6)
            .foregroundColor(Theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RoundIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(Theme.text)
            .frame(width: 40, height: 40)
            .background(Circle().fill(Theme.card))
            .overlay(Circle().stroke(Theme.line, lineWidth: 1))
            .contentShape(Circle())
    }
}

struct Glow: View {
    let color: Color
    @State private var on = false

    var body: some View {
        ZStack {
            RadialGradient(colors: [color.opacity(0.42), color.opacity(0)], center: .center, startRadius: 0, endRadius: 190)
                .frame(width: 380, height: 380)
                .offset(x: -30, y: 0)
                .scaleEffect(on ? 1.12 : 0.9)
                .opacity(on ? 1 : 0.65)
            RadialGradient(colors: [color.opacity(0.22), color.opacity(0)], center: .center, startRadius: 0, endRadius: 150)
                .frame(width: 300, height: 300)
                .offset(x: 120, y: 300)
                .scaleEffect(on ? 0.9 : 1.1)
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 3.6).repeatForever(autoreverses: true)) { on = true }
        }
    }
}

// MARK: - DotClock & DayBar from VoidDiary

struct ClockDot: Identifiable {
    let id: String
    let x: Int
    let y: Int
}

struct DotClock: View {
    let time: String
    let color: Color
    @State private var intro = false
    @State private var pulse = false

    static let glyph: [[String]] = [
        ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        ["11111", "00010", "00100", "00010", "00001", "10001", "01110"],
        ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
    ]

    var dots: [ClockDot] {
        let digits = time.compactMap { $0.wholeNumberValue }
        guard digits.count == 4 else { return [] }
        let xs = [0, 6, 14, 20]
        var out: [ClockDot] = []
        for (i, d) in digits.enumerated() {
            let g = DotClock.glyph[d]
            for row in 0..<7 {
                let chars = Array(g[row])
                for k in 0..<5 where chars[k] == "1" {
                    out.append(ClockDot(id: "\(i)-\(k)-\(row)", x: xs[i] + k, y: row))
                }
            }
        }
        return out
    }

    var body: some View {
        GeometryReader { g in
            let cell = g.size.width / 25
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    var p = Path()
                    let r = cell * 0.12
                    for row in 0..<7 {
                        for c in 0..<25 {
                            p.addEllipse(in: CGRect(x: (CGFloat(c) + 0.5) * cell - r, y: (CGFloat(row) + 0.5) * cell - r, width: r * 2, height: r * 2))
                        }
                    }
                    ctx.fill(p, with: .color(Theme.text.opacity(0.12)))
                }
                ForEach(dots) { d in
                    Circle()
                        .fill(color)
                        .frame(width: cell * 0.8, height: cell * 0.8)
                        .scaleEffect(intro ? 1 : 0.05)
                        .opacity(intro ? 1 : 0)
                        .offset(x: (CGFloat(d.x) + 0.1) * cell, y: (CGFloat(d.y) + 0.1) * cell)
                        .animation(.spring(response: 0.5, dampingFraction: 0.7).delay(Double(d.x) * 0.018), value: intro)
                        .transition(.scale.combined(with: .opacity))
                }
                ForEach([2, 4], id: \.self) { row in
                    Circle()
                        .fill(color)
                        .frame(width: cell * 0.8, height: cell * 0.8)
                        .opacity(pulse ? 1 : 0.2)
                        .offset(x: 12.1 * cell, y: (CGFloat(row) + 0.1) * cell)
                }
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: time)
        }
        .aspectRatio(25.0 / 7.0, contentMode: .fit)
        .onAppear {
            intro = true
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

struct DayBar: View {
    let progress: Double
    let color: Color
    @State private var shown = false

    var body: some View {
        GeometryReader { g in
            let n = 36
            let step = g.size.width / CGFloat(n)
            let d = min(step * 0.68, 8)
            HStack(spacing: 0) {
                ForEach(0..<n, id: \.self) { i in
                    let on = (Double(i) + 0.5) / Double(n) < progress
                    Circle()
                        .fill(on ? color : Theme.text.opacity(0.18))
                        .frame(width: d, height: d)
                        .frame(width: step)
                        .scaleEffect(shown ? 1 : 0.1)
                        .animation(.spring(response: 0.4, dampingFraction: 0.6).delay(0.35 + Double(i) * 0.012), value: shown)
                }
            }
        }
        .frame(height: 10)
        .onAppear { shown = true }
    }
}

struct ScreenScroll<Content: View>: View {
    var indicators = false
    let content: Content
    init(indicators: Bool = false, @ViewBuilder _ c: () -> Content) {
        self.indicators = indicators
        content = c()
    }
    var body: some View {
        ScrollView(showsIndicators: indicators) {
            content.frame(maxWidth: UIScreen.main.bounds.width)
        }
    }
}
