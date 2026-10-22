import SwiftUI

enum Theme {
    static let background = Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255)
    static let surface = Color(red: 23 / 255, green: 23 / 255, blue: 27 / 255)
    static let border = Color(red: 44 / 255, green: 44 / 255, blue: 52 / 255)
    static let danger = Color(red: 1, green: 107 / 255, blue: 107 / 255)

    #if os(tvOS)
        static let contentMaxWidth: CGFloat = 1100
    #else
        static let contentMaxWidth: CGFloat = 560
    #endif
}

private let avatarColors: [Color] = [
    Color(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255),
    Color(red: 0xFF / 255, green: 0x37 / 255, blue: 0x5F / 255),
    Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255),
    Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255),
    Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255),
    Color(red: 0x64 / 255, green: 0xD2 / 255, blue: 0xFF / 255),
    Color(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255),
    Color(red: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255),
]

/// Deterministic avatar colour derived from a user's name.
func avatarColor(_ name: String?) -> Color {
    let key = name.flatMap { $0.isEmpty ? nil : $0 } ?? "?"
    let hash = key.utf16.reduce(Int32(0)) { hash, unit in hash &* 31 &+ Int32(unit) }

    return avatarColors[Int(hash.magnitude) % avatarColors.count]
}

/// Up to two uppercase initials for a display name.
func avatarInitials(_ name: String?) -> String {
    let parts = (name ?? "").split(whereSeparator: \.isWhitespace)

    guard let first = parts.first?.first else {
        return "?"
    }

    let last = parts.count > 1 ? parts.last?.first.map(String.init) ?? "" : ""

    return (String(first) + last).uppercased()
}

extension View {
    /// Selectable rows: the tvOS card lift on TV, a plain tappable surface on
    /// touch devices.
    @ViewBuilder
    func rowButtonStyle() -> some View {
        #if os(tvOS)
            buttonStyle(.card)
        #else
            buttonStyle(.plain)
        #endif
    }
}

struct StatusRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
                .foregroundStyle(.secondary)
        }
    }
}
