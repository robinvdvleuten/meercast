import MeercastKit
import SwiftUI

enum Theme {
    static let background = Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255)
    static let surface = Color(red: 23 / 255, green: 23 / 255, blue: 27 / 255)
    static let border = Color(red: 44 / 255, green: 44 / 255, blue: 52 / 255)
    static let danger = Color(red: 1, green: 107 / 255, blue: 107 / 255)

    static let titleFont = Font.largeTitle.bold()
    static let episodeFont = Font.title3.weight(.semibold)
    static let metadataFont = Font.subheadline.weight(.medium)
    static let badgeFont = Font.caption.weight(.semibold)
    static let bodyFont = Font.body

    #if os(tvOS)
        static let contentMaxWidth: CGFloat = 1100
        static let heroColumnWidth: CGFloat = 900
        static let heroInset: CGFloat = 80
        static let headerHeight: CGFloat = 120
        static let detailSpacing: CGFloat = 20
        static let overviewWidth: CGFloat = 820
        static let logoMaxWidth: CGFloat = 560
        static let logoMaxHeight: CGFloat = 200
        static let progressWidth: CGFloat = 280
        static let avatarSize: CGFloat = 64
        static let profileAvatarSize: CGFloat = 180
        static let profileTileWidth: CGFloat = 220
        static let profileSpacing: CGFloat = 48
        static let quickConnectAvatarSize: CGFloat = 120
        static let quickConnectCodeSize: CGFloat = 104
        static let setupSpacing: CGFloat = 48
        static let serverChoicePadding: CGFloat = 32
        static let stepBadgeSize: CGFloat = 48
        static let setupMarkHeight: CGFloat = 54
        static let headerMarkHeight: CGFloat = 30
        static let upNextTileWidth: CGFloat = 640
        static let upNextTileHeight: CGFloat = 440
        static let upNextLogoHeight: CGFloat = 72
        static let upNextPadding: CGFloat = 28
        static let upNextSpacing: CGFloat = 12
        static let upNextCornerRadius: CGFloat = 24
        static let upNextRingSize: CGFloat = 72
        static let upNextCompactThumbnailHeight: CGFloat = 72
        static let upNextCompactPadding: CGFloat = 12
        static let upNextCompactSpacing: CGFloat = 20
        static let upNextCompactRingSize: CGFloat = 56
        static let upNextCompactMaxWidth: CGFloat = 620
        static let transportLogoHeight: CGFloat = 80
        static let transportLogoMaxWidth: CGFloat = 480
        static let transportSpacing: CGFloat = 16
        static let transportTrackHeight: CGFloat = 10
        static let transportFocusedTrackHeight: CGFloat = 16
        static let transportScrimHeight: CGFloat = 420
        static let scrubPreviewWidth: CGFloat = 320
        static let scrubPreviewCornerRadius: CGFloat = 12
    #else
        static let contentMaxWidth: CGFloat = 560
        static let heroColumnWidth: CGFloat = 520
        static let heroInset: CGFloat = 32
        static let headerHeight: CGFloat = 64
        static let detailSpacing: CGFloat = 14
        static let overviewWidth: CGFloat = 520
        static let logoMaxWidth: CGFloat = 300
        static let logoMaxHeight: CGFloat = 110
        static let progressWidth: CGFloat = 140
        static let avatarSize: CGFloat = 36
        static let profileAvatarSize: CGFloat = 84
        static let profileTileWidth: CGFloat = 100
        static let profileSpacing: CGFloat = 20
        static let quickConnectAvatarSize: CGFloat = 56
        static let quickConnectCodeSize: CGFloat = 48
        static let setupSpacing: CGFloat = 28
        static let serverChoicePadding: CGFloat = 16
        static let stepBadgeSize: CGFloat = 28
        static let setupMarkHeight: CGFloat = 26
        static let headerMarkHeight: CGFloat = 14
        static let upNextTileWidth: CGFloat = 310
        static let upNextTileHeight: CGFloat = 206
        static let upNextLogoHeight: CGFloat = 40
        static let upNextPadding: CGFloat = 14
        static let upNextSpacing: CGFloat = 6
        static let upNextCornerRadius: CGFloat = 18
        static let upNextRingSize: CGFloat = 34
        // 56 pt high, and narrow enough for an iPhone in portrait.
        static let upNextCompactThumbnailHeight: CGFloat = 44
        static let upNextCompactPadding: CGFloat = 6
        static let upNextCompactSpacing: CGFloat = 12
        static let upNextCompactRingSize: CGFloat = 34
        static let upNextCompactMaxWidth: CGFloat = 320
    #endif
}

/// Remote artwork that fades in once loaded. Responses go through the
/// shared `URLCache` (sized in `MeercastApp`), and Jellyfin's tagged image
/// URLs are strongly cacheable, so artwork is not refetched on every view.
struct ArtworkImage<Fallback: View>: View {
    let url: URL
    let contentMode: ContentMode
    var fadeIn: Animation = .motionFade
    /// Shows a shimmering surface while loading instead of nothing.
    var shimmers = false
    /// Runs when the image has loaded and starts fading in.
    var onLoad: (() -> Void)?
    @ViewBuilder let fallback: Fallback

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: fadeIn)) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: contentMode).transition(.opacity)
                    .onAppear { onLoad?() }
            case .failure:
                fallback
            default:
                if shimmers {
                    Theme.surface.shimmer(isActive: true)
                } else {
                    Color.clear
                }
            }
        }
        // A new URL starts a fresh load instead of cross-fading over the
        // previous image.
        .id(url)
    }
}

/// The folded M logo in its brand colours, scaling with the text beside it.
struct BrandMark: View {
    @ScaledMetric private var height: CGFloat

    init(height: CGFloat, relativeTo textStyle: Font.TextStyle) {
        _height = ScaledMetric(wrappedValue: height, relativeTo: textStyle)
    }

    var body: some View {
        Image(decorative: "Logo")
            .resizable()
            .scaledToFit()
            .frame(height: height)
    }
}

/// A user's profile photo, falling back to coloured initials.
struct UserAvatar: View {
    let name: String?
    let imageURL: URL?
    let size: CGFloat

    var body: some View {
        Text(avatarInitials(name))
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(avatarColor(name))
            .overlay {
                if let imageURL {
                    ArtworkImage(url: imageURL, contentMode: .fill)
                }
            }
            .clipShape(.circle)
            .accessibilityHidden(true)
    }
}

extension ArtworkImage where Fallback == Color {
    init(url: URL, contentMode: ContentMode, shimmers: Bool = false) {
        self.init(url: url, contentMode: contentMode, shimmers: shimmers) { Color.clear }
    }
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
    /// The one dominant action, filled with the coral accent. tvOS fills a
    /// tinted bordered button and turns it white while focused.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        #if os(tvOS)
            buttonStyle(.bordered).tint(.accentColor)
        #else
            buttonStyle(.borderedProminent)
        #endif
    }

    @ViewBuilder
    func secondaryActionStyle() -> some View {
        #if os(tvOS)
            buttonStyle(.bordered)
        #else
            buttonStyle(.bordered).tint(.white)
        #endif
    }

    /// For labels that draw their own focus effect (`ProfileTile`), so the
    /// system adds no platter; on iOS they give press feedback. tvOS still
    /// lifts and glazes the first image in the label; labels with images that
    /// must keep their look use `SelfFocusedButtonStyle`.
    @ViewBuilder
    func profileButtonStyle() -> some View {
        #if os(tvOS)
            buttonStyle(.borderless)
        #else
            buttonStyle(PressableButtonStyle())
        #endif
    }
}

/// The label as it is, with no focus effect of the system's: no platter, and
/// none of the lift and Liquid Glass `.borderless` gives the first image in
/// a tvOS label (which turned the Up Next card's coral ring white). The
/// label shows focus itself through `\.isFocused` (`TransportBar`,
/// `UpNextCompactCard`).
struct SelfFocusedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
    }
}

/// An action label over artwork or video. tvOS colours unfocused bordered
/// labels with the accent, which is hard to read over artwork; keep them
/// white and switch to dark once the focused platter turns white.
struct ActionLabel: View {
    private let title: Text
    private let systemImage: String?

    #if os(tvOS)
        @Environment(\.isFocused) private var isFocused
    #endif

    init(title: LocalizedStringKey, systemImage: String? = nil) {
        self.title = Text(title)
        self.systemImage = systemImage
    }

    /// For a title that is already localized, such as a skip prompt's.
    init(verbatim title: String, systemImage: String? = nil) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
    }

    var body: some View {
        Group {
            if let systemImage {
                Label {
                    title
                } icon: {
                    Image(systemName: systemImage)
                }
            } else {
                title
            }
        }
        #if os(tvOS)
            .foregroundStyle(isFocused ? Color.black : Color.white)
        #endif
    }
}

/// Year, runtime, official rating, and community rating, in the caller's font.
struct MediaMetadataLine: View {
    let media: CurrentMedia

    var body: some View {
        let parts = [media.productionYear.map(String.init), media.runtimeLabel].compactMap(\.self)

        HStack(spacing: 10) {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
            }

            if let officialRating = media.officialRating {
                Text(officialRating)
                    .font(Theme.badgeFont)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.6)))
            }

            if let communityRating = media.communityRating {
                Label(communityRating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .foregroundStyle(.white.opacity(0.8))
    }
}

/// A resumable item's progress bar and "12 min left". The bar fills to its
/// value when it appears and when the value changes; with Reduce Motion it
/// shows the value at once.
struct ResumeProgressRow: View {
    let progress: Double
    let remainingLabel: String

    @State private var shownProgress = 0.0
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: shownProgress)
                .progressViewStyle(.linear)
                .frame(width: Theme.progressWidth)
                .onChange(of: progress, initial: true) { _, progress in
                    if motion.reduceMotion {
                        shownProgress = progress
                    } else {
                        withAnimation(.motionFill) {
                            shownProgress = progress
                        }
                    }
                }

            Text(remainingLabel)
                .foregroundStyle(.white.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatusRow: View {
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
                .foregroundStyle(.secondary)
        }
    }
}
