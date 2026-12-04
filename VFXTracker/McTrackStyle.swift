import SwiftUI
import UIKit
import CoreText

enum McTrackStyle {
    static let accent = Color(red:247/255.0, green:74/255.0, blue:74/255.0)
    static let background = Color(red:17/255.0, green:16/255.0, blue:17/255.0)
    static let surface = Color(red:29/255.0, green:26/255.0, blue:27/255.0)
    static let text = Color(red:232/255.0, green:230/255.0, blue:228/255.0)
    static func glass<S: InsettableShape>(_ shape: S, active: Bool = false) -> some View {
        shape.fill(Color.clear)
            .background(.ultraThinMaterial, in: shape).environment(\.colorScheme, .dark)
            .overlay(shape.fill(.black.opacity(0.036)))
            .overlay(shape.strokeBorder(active ? accent.opacity(0.85) : .white.opacity(0.33), lineWidth: 1))
            .shadow(color: active ? accent.opacity(0.22) : .clear, radius: 4)
    }
}
struct McTrackWordmark: View {
    let size: CGFloat
    var recordingGlow = false
    var accentGlow = false
    private static let baseFont: UIFont = {
        if let url = Bundle.main.url(forResource: "Teko-SemiBold", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return UIFont(name: "Teko-SemiBold", size: 40) ?? UIFont.systemFont(ofSize: 40, weight: .semibold).withSize(32)
    }()
    private func letter(_ value: String, scale: CGFloat, color: Color) -> some View {
        Text(value).font(Font(Self.baseFont.withSize(size * scale * Self.baseFont.pointSize / 40))).foregroundStyle(color)
            .shadow(color: color.opacity(recordingGlow ? 0.65 : (accentGlow && (value == "T" || value == "RACK") ? 0.32 : 0)), radius: recordingGlow ? 3 : 5)
            .shadow(color: color.opacity(recordingGlow ? 0.28 : 0), radius: 8)
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.005) {
            letter("M", scale: 1, color: McTrackStyle.text)
            letter("C", scale: 0.76, color: McTrackStyle.text)
            letter("T", scale: 1, color: McTrackStyle.accent)
            letter("RACK", scale: 0.76, color: McTrackStyle.accent)
        }.fixedSize().scaleEffect(x: 1, y: 0.85).accessibilityElement(children: .ignore).accessibilityLabel("McTrack")
    }
}
