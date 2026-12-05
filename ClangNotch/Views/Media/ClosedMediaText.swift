import AppKit
import SwiftUI

// Fork addition: closed-notch track title, artist text, and progress line.
// Upstream's closed now playing wings show the artwork on the left and the bars on the right.
// This adds the title beside the artwork, the artist beside the bars, and a thin progress line
// along the closed notch's bottom edge. Everything else (when the wings show, the small bars
// while agents work, how they leave when the music stops) stays upstream's. Kept in this one
// file so it can be carried onto each new upstream version with a few lines in
// ClangNotchContentView (search "ClosedMediaText").

enum ClosedMediaText {
    static let titleCap: CGFloat = 110
    static let artistCap: CGFloat = 100
    static let gap: CGFloat = 6
    static let titleWeight: NSFont.Weight = .medium
    static let artistWeight: NSFont.Weight = .regular

    static func measure(_ text: String, _ weight: NSFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: weight)]).width)
    }

    static func artist(of playing: NowPlaying?) -> String? {
        guard let artist = playing?.artist, !artist.isEmpty else { return nil }
        return artist
    }

    static func titleWidth(_ playing: NowPlaying?) -> CGFloat {
        guard let title = playing?.title, !title.isEmpty else { return 0 }
        return min(titleCap, measure(title, titleWeight))
    }

    static func artistWidth(_ playing: NowPlaying?) -> CGFloat {
        artist(of: playing).map { min(artistCap, measure($0, artistWeight)) } ?? 0
    }

    /// What the left wing takes past the artwork: the gap and the title, 0 without a title.
    static func leftExtra(_ playing: NowPlaying?) -> CGFloat {
        let width = titleWidth(playing)
        return width > 0 ? gap + width : 0
    }

    /// What the right wing takes before the bars: the artist and the gap, 0 without an artist.
    static func rightExtra(_ playing: NowPlaying?) -> CGFloat {
        let width = artistWidth(playing)
        return width > 0 ? width + gap : 0
    }
}

/// One line of the closed wing, cut at `width` with its end faded when it doesn't fit.
struct ClosedMediaLine: View {
    let text: String
    let weight: NSFont.Weight
    let width: CGFloat
    let opacity: Double

    var body: some View {
        let overflows = ClosedMediaText.measure(text, weight) > width + 0.5
        Text(text)
            .font(.system(size: 10, weight: weight == .medium ? .medium : .regular))
            .foregroundColor(NotchPalette.ink.opacity(opacity))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: width, alignment: .leading)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black, location: overflows ? 0.82 : 1),
                                         .init(color: overflows ? .clear : .black, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .id(text)
            .transition(.opacity)
    }
}

/// The title, after the artwork in the left wing.
struct ClosedMediaTitle: View {
    let playing: NowPlaying

    var body: some View {
        let width = ClosedMediaText.titleWidth(playing)
        if width > 0 {
            ClosedMediaLine(text: playing.title, weight: ClosedMediaText.titleWeight, width: width, opacity: 0.9)
        }
    }
}

/// The artist, before the bars in the right wing.
struct ClosedMediaArtist: View {
    let playing: NowPlaying

    var body: some View {
        if let artist = ClosedMediaText.artist(of: playing) {
            ClosedMediaLine(text: artist, weight: ClosedMediaText.artistWeight,
                            width: ClosedMediaText.artistWidth(playing), opacity: 0.6)
                .padding(.trailing, ClosedMediaText.gap)
        }
    }
}

/// A thin line along the closed notch's bottom edge, in the artwork's colour, as far as playback
/// has gone. Nothing when the track's length or position isn't known.
struct ClosedMediaProgress: View {
    let playing: NowPlaying

    var body: some View {
        if let duration = playing.duration, duration > 0, playing.position(at: Date()) != nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                GeometryReader { geometry in
                    let done = min(1, max(0, (playing.position(at: context.date) ?? 0) / duration))
                    ZStack(alignment: .leading) {
                        Capsule().fill(NotchPalette.ink.opacity(0.08))
                        Capsule().fill(Color(nsColor: playing.accent ?? .white).opacity(0.75))
                            .frame(width: geometry.size.width * done)
                    }
                }
                .frame(height: 2)
            }
            .allowsHitTesting(false)
        }
    }
}
