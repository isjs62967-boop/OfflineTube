import Foundation
import SwiftUI

// MARK: - Theme Colors

enum OfflineTubeTheme {
    static let background = Color(red: 15.0 / 255.0, green: 15.0 / 255.0, blue: 15.0 / 255.0) // #0F0F0F
    static let surface = Color(red: 39.0 / 255.0, green: 39.0 / 255.0, blue: 39.0 / 255.0)    // #272727
    static let secondaryText = Color(white: 0.67)
    static let accentRed = Color(red: 1.0, green: 0.0, blue: 0.2)
}

// MARK: - Video Source

enum VideoSource: Equatable, Hashable {
    case localFile(URL)
    case photoLibrary(localIdentifier: String)
}

// MARK: - Video Comment

struct VideoComment: Identifiable, Codable, Hashable {
    let id: String
    let author: String
    let text: String
    let likeCount: String?
    let publishedTime: String?
}

// MARK: - Imported Photo Library Reference (Persisted Offline)

struct ImportedGalleryVideoRecord: Codable, Equatable, Hashable {
    let localIdentifier: String
    let originalFilename: String
    let youtubeID: String?
    let addedAt: Date
}

// MARK: - Video Item

struct VideoItem: Identifiable, Hashable {
    let id: String
    let source: VideoSource
    let fileName: String
    let youtubeID: String?
    var title: String
    var authorName: String
    var authorURL: String?
    var descriptionText: String?
    var comments: [VideoComment]
    var thumbnailLocalPath: String?
    var durationSeconds: Double?

    var youtubeWatchURL: String? {
        guard let youtubeID, !youtubeID.isEmpty else { return nil }
        return "https://www.youtube.com/watch?v=\(youtubeID)"
    }

    var isFromPhotoLibrary: Bool {
        if case .photoLibrary = source { return true }
        return false
    }

    static func == (lhs: VideoItem, rhs: VideoItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.authorName == rhs.authorName &&
        lhs.descriptionText == rhs.descriptionText &&
        lhs.comments == rhs.comments &&
        lhs.thumbnailLocalPath == rhs.thumbnailLocalPath &&
        lhs.durationSeconds == rhs.durationSeconds
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Channel Summary

struct ChannelSummary: Identifiable, Hashable {
    var id: String { authorName }
    let authorName: String
    let authorURL: String?
    let videoCount: Int
}

// MARK: - Cached Metadata Entry

struct CachedVideoMetadata: Codable, Equatable {
    let youtubeID: String
    let youtubeURL: String?
    let title: String
    let authorName: String
    let authorURL: String?
    let descriptionText: String?
    let comments: [VideoComment]?
    let thumbnailFileName: String?
    let isHighResThumbnail: Bool?
    let updatedAt: Date
}

// MARK: - Optional videos.json Entry

struct LocalVideosJSONEntry: Codable {
    let fileName: String?
    let file: String?
    let id: String?
    let youtubeID: String?
    let title: String?
    let author: String?
    let authorName: String?
    let channel: String?
    let uploader: String?
    let authorURL: String?
    let channelURL: String?
    let descriptionText: String?
    let thumbnail: String?

    enum CodingKeys: String, CodingKey {
        case fileName = "filename"
        case file
        case id
        case youtubeID = "youtube_id"
        case title
        case author
        case authorName = "author_name"
        case channel
        case uploader
        case authorURL = "author_url"
        case channelURL = "channel_url"
        case descriptionText = "description"
        case thumbnail
    }

    var resolvedAuthor: String? {
        [authorName, author, channel, uploader]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var resolvedAuthorURL: String? {
        [authorURL, channelURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var resolvedFileKey: String? {
        [fileName, file]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var resolvedVideoID: String? {
        [youtubeID, id]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

// MARK: - YouTube oEmbed Response

struct YouTubeOEmbedResponse: Codable {
    let title: String?
    let authorName: String?
    let authorURL: String?
    let thumbnailURL: String?

    enum CodingKeys: String, CodingKey {
        case title
        case authorName = "author_name"
        case authorURL = "author_url"
        case thumbnailURL = "thumbnail_url"
    }
}

// MARK: - YouTube ID Parser

enum YouTubeIDParser {
    private static let idPattern = "[A-Za-z0-9_-]{11}"

    static func extractVideoID(from fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension
        let cleaned = stem.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Exact 11-character YouTube ID filename (e.g. bJrEwFlmaq0.mp4)
        if matchesExactID(cleaned) {
            return cleaned
        }

        // 2. Known URL / separator patterns (supports https_youtu.be_ID, youtu.be/ID, watch?v=ID, v_ID, shorts/ID, embed/ID)
        let patterns: [String] = [
            #"(?:youtu\.be[/_]|youtube\.com[/_]shorts[/_]|youtube\.com[/_]embed[/_]|youtube\.com[/_]live[/_])([A-Za-z0-9_-]{11})(?:[^A-Za-z0-9_-]|$)"#,
            #"(?:[?&_]v[=_])([A-Za-z0-9_-]{11})(?:[^A-Za-z0-9_-]|$)"#,
            #"\[([A-Za-z0-9_-]{11})\]"#,
            #"\(([A-Za-z0-9_-]{11})\)"#,
            #"(?:^|[_\-\s])([A-Za-z0-9_-]{11})$"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                if let match = regex.firstMatch(in: cleaned, options: [], range: range),
                   match.numberOfRanges > 1,
                   let idRange = Range(match.range(at: 1), in: cleaned) {
                    let candidate = String(cleaned[idRange])
                    if matchesExactID(candidate) {
                        return candidate
                    }
                }
            }
        }

        return nil
    }

    static func youtubeWatchURL(for videoID: String) -> String {
        "https://www.youtube.com/watch?v=\(videoID)"
    }

    private static func matchesExactID(_ value: String) -> Bool {
        guard value.count == 11 else { return false }
        let regex = try? NSRegularExpression(pattern: "^\(idPattern)$")
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex?.firstMatch(in: value, options: [], range: range) != nil
    }

    static func fallbackTitle(from fileName: String) -> String {
        let stem = (fileName as NSString).deletingPathExtension
        let replaced = stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return replaced.isEmpty ? fileName : replaced
    }
}

// MARK: - Formatting & Avatar Helpers

enum FormattingHelper {
    static func formatDuration(_ seconds: Double?) -> String? {
        guard let seconds = seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    static func videoCountLabel(_ count: Int) -> String {
        "\(count) видео"
    }
}

struct AuthorAvatarView: View {
    let authorName: String
    var size: CGFloat = 38

    private var initial: String {
        let trimmed = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    private var backgroundColor: Color {
        var hash: UInt64 = 5381
        for scalar in authorName.lowercased().unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ UInt64(scalar.value)
        }
        let palette: [Color] = [
            Color(red: 0.85, green: 0.24, blue: 0.28),
            Color(red: 0.16, green: 0.56, blue: 0.86),
            Color(red: 0.17, green: 0.65, blue: 0.45),
            Color(red: 0.84, green: 0.48, blue: 0.15),
            Color(red: 0.58, green: 0.34, blue: 0.84),
            Color(red: 0.15, green: 0.64, blue: 0.72),
            Color(red: 0.82, green: 0.26, blue: 0.56),
            Color(red: 0.42, green: 0.62, blue: 0.22),
            Color(red: 0.74, green: 0.54, blue: 0.18),
            Color(red: 0.33, green: 0.44, blue: 0.86)
        ]
        return palette[Int(hash % UInt64(palette.count))]
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(backgroundColor)
            Text(initial)
                .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
