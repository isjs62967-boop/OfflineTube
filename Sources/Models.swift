import Foundation
import SwiftUI

// MARK: - Theme Colors

enum OfflineTubeTheme {
    static let background = Color(red: 15.0 / 255.0, green: 15.0 / 255.0, blue: 15.0 / 255.0) // #0F0F0F
    static let surface = Color(red: 39.0 / 255.0, green: 39.0 / 255.0, blue: 39.0 / 255.0)    // #272727
    static let secondaryText = Color(white: 0.67)
    static let accentRed = Color(red: 1.0, green: 0.0, blue: 0.2)
}

// MARK: - AI Provider Selection (Keys Stored Locally on Device Only)

enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case none = "none"
    case gemini = "gemini"
    case deepseek = "deepseek"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Выключен (локальный поиск)"
        case .gemini: return "Gemini 3.5 Flash"
        case .deepseek: return "DeepSeek V4.1 Flash (1214)"
        }
    }

    var shortBadge: String {
        switch self {
        case .none: return "Локально"
        case .gemini: return "Gemini"
        case .deepseek: return "DeepSeek"
        }
    }
}

// MARK: - YouTube Search Candidate (For User Choice & AI Disambiguation)

struct YouTubeSearchCandidate: Identifiable, Hashable, Codable {
    var id: String { videoID }
    let videoID: String
    let title: String
    let authorName: String
    let durationText: String?
    let thumbnailURLString: String

    var thumbnailURL: URL? {
        URL(string: thumbnailURLString)
    }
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

// MARK: - Imported Photo Library Reference (Persisted Offline — Only localIdentifier + filename)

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
    var youtubeID: String?
    var title: String
    var authorName: String
    var authorURL: String?
    var descriptionText: String?
    var comments: [VideoComment]
    var thumbnailLocalPath: String?
    var durationSeconds: Double?
    var needsUserMatch: Bool = false

    var youtubeWatchURL: String? {
        guard let youtubeID, !youtubeID.isEmpty else { return nil }
        return "https://www.youtube.com/watch?v=\(youtubeID)"
    }

    var isFromPhotoLibrary: Bool {
        if case .photoLibrary = source { return true }
        return false
    }

    var isDownloadedInApp: Bool {
        if case .localFile(let url) = source {
            return url.path.contains("OfflineTubeDownloads")
        }
        return false
    }

    static func == (lhs: VideoItem, rhs: VideoItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.youtubeID == rhs.youtubeID &&
        lhs.title == rhs.title &&
        lhs.authorName == rhs.authorName &&
        lhs.descriptionText == rhs.descriptionText &&
        lhs.comments == rhs.comments &&
        lhs.thumbnailLocalPath == rhs.thumbnailLocalPath &&
        lhs.durationSeconds == rhs.durationSeconds &&
        lhs.needsUserMatch == rhs.needsUserMatch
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

// MARK: - Persisted Cache Store

struct PersistedMetadataStore: Codable {
    var videosByID: [String: CachedVideoMetadata]
    var videoIDByLookupKey: [String: String]
    var uncertainLookupKeys: Set<String>?
    var ignoredLookupKeys: Set<String>?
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

// MARK: - 3-Step YouTube Lookup Classifier

enum YouTubeLookupCandidate: Equatable {
    case directURL(videoID: String)
    case bareOrEmbeddedID(videoID: String, fallbackSearchTitle: String)
    case titleSearch(query: String)
    case cameraOrSystemRecording
}

enum YouTubeIDParser {
    private static let idPattern = "[A-Za-z0-9_-]{11}"
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    static func stripVideoExtension(from fileName: String) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (trimmed as NSString).pathExtension.lowercased()
        if videoExtensions.contains(ext) || !ext.isEmpty {
            return (trimmed as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    static func cleanSearchTitle(from fileName: String) -> String {
        let stem = stripVideoExtension(from: fileName)
        let replaced = stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return replaced.isEmpty ? fileName : replaced
    }

    /// Detects standard iPhone camera / screen recording filenames that shouldn't be searched on YouTube.
    static func isLikelyCameraOrSystemRecording(_ stem: String) -> Bool {
        let upper = stem.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let patterns = [
            #"^IMG[_ -]?\d+$"#,
            #"^MOV[_ -]?\d+$"#,
            #"^VID[_ -]?\d+([_-]\d+)?$"#,
            #"^MVI[_ -]?\d+$"#,
            #"^RPREPLAY[_ -].*$"#,
            #"^FULLSIZERENDER(\s*\(\d+\))?$"#,
            #"^TRIM\.[A-F0-9-]+$"#,
            #"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$"#,
            #"^\d{4}[-_]\d{2}[-_]\d{2}[ _-]\d{2}[-_]\d{2}[-_]\d{2}$"#,
            #"^VIDEO[_ -][0-9A-F]{6,}$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(upper.startIndex..<upper.endIndex, in: upper)
                if regex.firstMatch(in: upper, options: [], range: range) != nil {
                    return true
                }
            }
        }
        return false
    }

    static func classify(fileName: String) -> YouTubeLookupCandidate {
        let stem = stripVideoExtension(from: fileName)
        let cleanTitle = cleanSearchTitle(from: fileName)

        // STEP 1: Direct YouTube URL (standard or filename-escaped)
        if let urlID = extractIDFromDirectURL(in: stem) {
            return .directURL(videoID: urlID)
        }

        // Skip obvious camera/system recordings before Step 2/3
        if isLikelyCameraOrSystemRecording(stem) {
            return .cameraOrSystemRecording
        }

        // STEP 2: Bare 11-char Video ID or embedded in brackets / after hyphen
        if let bareID = extractBareOrEmbeddedID(in: stem) {
            return .bareOrEmbeddedID(videoID: bareID, fallbackSearchTitle: cleanTitle)
        }

        // STEP 3: Title search query
        return .titleSearch(query: cleanTitle)
    }

    /// Extracts video ID from a pasted YouTube link or bare 11-char ID (used by Downloader & Manual Picker).
    static func extractVideoIDFromUserInput(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let urlID = extractIDFromDirectURL(in: trimmed) {
            return urlID
        }
        if matchesExactID(trimmed) {
            return trimmed
        }
        return nil
    }

    static func extractVideoID(from fileName: String) -> String? {
        switch classify(fileName: fileName) {
        case .directURL(let id):
            return id
        case .bareOrEmbeddedID(let id, _):
            return id
        case .titleSearch, .cameraOrSystemRecording:
            return nil
        }
    }

    static func youtubeWatchURL(for videoID: String) -> String {
        "https://www.youtube.com/watch?v=\(videoID)"
    }

    static func fallbackTitle(from fileName: String) -> String {
        cleanSearchTitle(from: fileName)
    }

    /// Computes normalized token overlap score (0.0...1.0) to judge if a search result matches a filename well.
    static func titleSimilarityScore(query: String, candidateTitle: String) -> Double {
        let qTokens = significantTokens(from: query)
        let cTokens = significantTokens(from: candidateTitle)
        guard !qTokens.isEmpty, !cTokens.isEmpty else { return 0 }
        let overlap = qTokens.intersection(cTokens).count
        return Double(overlap) / Double(min(qTokens.count, cTokens.count))
    }

    private static func significantTokens(from text: String) -> Set<String> {
        let lowered = text.lowercased()
        let cleaned = lowered.replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
        let parts = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        return Set(parts.filter { $0.count >= 2 })
    }

    // MARK: - Private Step 1 & Step 2 Helpers

    private static func extractIDFromDirectURL(in text: String) -> String? {
        let urlPatterns: [String] = [
            #"(?:youtu\.be[/_:+]|youtube\.com[/_]shorts[/_]|youtube\.com[/_]embed[/_]|youtube\.com[/_]live[/_])([A-Za-z0-9_-]{11})(?:[^A-Za-z0-9_-]|$)"#,
            #"(?:youtube\.com[^\s]*?[?&_]v[=_])([A-Za-z0-9_-]{11})(?:[^A-Za-z0-9_-]|$)"#,
            #"(?:[?&_]v[=_])([A-Za-z0-9_-]{11})(?:[^A-Za-z0-9_-]|$)"#
        ]
        for pattern in urlPatterns {
            if let candidate = firstCapturedGroup(in: text, pattern: pattern), matchesExactID(candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func extractBareOrEmbeddedID(in text: String) -> String? {
        if matchesExactID(text) && isPlausibleYouTubeID(text, strictWordCheck: false) {
            return text
        }

        let bracketPatterns = [
            #"\[([A-Za-z0-9_-]{11})\]"#,
            #"\(([A-Za-z0-9_-]{11})\)"#
        ]
        for pattern in bracketPatterns {
            if let candidate = firstCapturedGroup(in: text, pattern: pattern), matchesExactID(candidate) {
                return candidate
            }
        }

        if let candidate = firstCapturedGroup(in: text, pattern: #"-([A-Za-z0-9_-]{11})$"#),
           matchesExactID(candidate),
           isPlausibleYouTubeID(candidate, strictWordCheck: true) {
            return candidate
        }

        return nil
    }

    private static func firstCapturedGroup(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let idRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[idRange])
    }

    private static func matchesExactID(_ value: String) -> Bool {
        guard value.count == 11 else { return false }
        let regex = try? NSRegularExpression(pattern: "^\(idPattern)$")
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex?.firstMatch(in: value, options: [], range: range) != nil
    }

    private static func isPlausibleYouTubeID(_ value: String, strictWordCheck: Bool) -> Bool {
        guard !strictWordCheck else {
            let hasDigit = value.rangeOfCharacter(from: .decimalDigits) != nil
            let hasSymbol = value.contains("_") || value.contains("-")
            let uppercaseCount = value.filter(\.isUppercase).count
            let lowercaseCount = value.filter(\.isLowercase).count
            if hasDigit || hasSymbol { return true }
            return uppercaseCount >= 2 && lowercaseCount >= 2 && !value.first!.isUppercase
        }
        if value.uppercased().hasPrefix("IMG_") || value.uppercased().hasPrefix("VID_") || value.uppercased().hasPrefix("MOV_") {
            return false
        }
        return true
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

    static func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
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

// MARK: - Persistent Player & AI Settings (Device-Local Only)

@MainActor
final class PlayerSettingsManager: ObservableObject {
    private let defaults = UserDefaults.standard

    // Player settings
    @Published var autoLoadAllGalleryVideos: Bool {
        didSet { defaults.set(autoLoadAllGalleryVideos, forKey: Keys.autoLoadAllGalleryVideos) }
    }
    @Published var autoplayNext: Bool {
        didSet { defaults.set(autoplayNext, forKey: Keys.autoplayNext) }
    }
    @Published var loopVideo: Bool {
        didSet { defaults.set(loopVideo, forKey: Keys.loopVideo) }
    }
    @Published var seekIntervalSeconds: Int {
        didSet { defaults.set(seekIntervalSeconds, forKey: Keys.seekIntervalSeconds) }
    }
    @Published var fillScreen: Bool {
        didSet { defaults.set(fillScreen, forKey: Keys.fillScreen) }
    }
    @Published var controlsAutoHideSeconds: Double {
        didSet { defaults.set(controlsAutoHideSeconds, forKey: Keys.controlsAutoHideSeconds) }
    }
    @Published var keepScreenAwake: Bool {
        didSet { defaults.set(keepScreenAwake, forKey: Keys.keepScreenAwake) }
    }
    @Published var showRemainingTime: Bool {
        didSet { defaults.set(showRemainingTime, forKey: Keys.showRemainingTime) }
    }

    // AI Matching Settings (API keys entered on device, never hardcoded in repo)
    @Published var selectedAIProvider: AIProvider {
        didSet { defaults.set(selectedAIProvider.rawValue, forKey: Keys.selectedAIProvider) }
    }
    @Published var geminiAPIKey: String {
        didSet { defaults.set(geminiAPIKey, forKey: Keys.geminiAPIKey) }
    }
    @Published var geminiModelName: String {
        didSet { defaults.set(geminiModelName, forKey: Keys.geminiModelName) }
    }
    @Published var deepseekAPIKey: String {
        didSet { defaults.set(deepseekAPIKey, forKey: Keys.deepseekAPIKey) }
    }
    @Published var deepseekModelName: String {
        didSet { defaults.set(deepseekModelName, forKey: Keys.deepseekModelName) }
    }

    static let availableSeekIntervals: [Int] = [5, 10, 15, 30]
    static let availableAutoHideOptions: [(label: String, value: Double)] = [
        ("2 сек", 2.0),
        ("3.5 сек", 3.5),
        ("5 сек", 5.0),
        ("Никогда", 0.0)
    ]

    enum Keys {
        static let autoLoadAllGalleryVideos = "OfflineTube.Settings.autoLoadAllGalleryVideos"
        static let autoplayNext = "OfflineTube.Settings.autoplayNext"
        static let loopVideo = "OfflineTube.Settings.loopVideo"
        static let seekIntervalSeconds = "OfflineTube.Settings.seekIntervalSeconds"
        static let fillScreen = "OfflineTube.Settings.fillScreen"
        static let controlsAutoHideSeconds = "OfflineTube.Settings.controlsAutoHideSeconds"
        static let keepScreenAwake = "OfflineTube.Settings.keepScreenAwake"
        static let showRemainingTime = "OfflineTube.Settings.showRemainingTime"

        static let selectedAIProvider = "OfflineTube.AI.selectedProvider"
        static let geminiAPIKey = "OfflineTube.AI.geminiAPIKey"
        static let geminiModelName = "OfflineTube.AI.geminiModelName"
        static let deepseekAPIKey = "OfflineTube.AI.deepseekAPIKey"
        static let deepseekModelName = "OfflineTube.AI.deepseekModelName"
    }

    init() {
        self.autoLoadAllGalleryVideos = defaults.object(forKey: Keys.autoLoadAllGalleryVideos) as? Bool ?? true
        self.autoplayNext = defaults.object(forKey: Keys.autoplayNext) as? Bool ?? true
        self.loopVideo = defaults.object(forKey: Keys.loopVideo) as? Bool ?? false

        let savedSeek = defaults.integer(forKey: Keys.seekIntervalSeconds)
        self.seekIntervalSeconds = Self.availableSeekIntervals.contains(savedSeek) ? savedSeek : 10

        self.fillScreen = defaults.object(forKey: Keys.fillScreen) as? Bool ?? false

        if defaults.object(forKey: Keys.controlsAutoHideSeconds) != nil {
            self.controlsAutoHideSeconds = defaults.double(forKey: Keys.controlsAutoHideSeconds)
        } else {
            self.controlsAutoHideSeconds = 3.5
        }

        self.keepScreenAwake = defaults.object(forKey: Keys.keepScreenAwake) as? Bool ?? true
        self.showRemainingTime = defaults.object(forKey: Keys.showRemainingTime) as? Bool ?? false

        let savedProviderRaw = defaults.string(forKey: Keys.selectedAIProvider) ?? AIProvider.none.rawValue
        self.selectedAIProvider = AIProvider(rawValue: savedProviderRaw) ?? .none

        self.geminiAPIKey = defaults.string(forKey: Keys.geminiAPIKey) ?? ""
        self.geminiModelName = defaults.string(forKey: Keys.geminiModelName) ?? "gemini-3.5-flash"
        self.deepseekAPIKey = defaults.string(forKey: Keys.deepseekAPIKey) ?? ""
        self.deepseekModelName = defaults.string(forKey: Keys.deepseekModelName) ?? "deepseek-flash"
    }

    var isActiveAIConfigured: Bool {
        switch selectedAIProvider {
        case .none:
            return false
        case .gemini:
            return !geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .deepseek:
            return !deepseekAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var backwardIconName: String {
        switch seekIntervalSeconds {
        case 5: return "gobackward.5"
        case 15: return "gobackward.15"
        case 30: return "gobackward.30"
        default: return "gobackward.10"
        }
    }

    var forwardIconName: String {
        switch seekIntervalSeconds {
        case 5: return "goforward.5"
        case 15: return "goforward.15"
        case 30: return "goforward.30"
        default: return "goforward.10"
        }
    }

    /// Snapshot safe to read from background actors.
    nonisolated static func readAIConfigSnapshot() -> AIConfigSnapshot {
        let d = UserDefaults.standard
        let providerRaw = d.string(forKey: Keys.selectedAIProvider) ?? AIProvider.none.rawValue
        let provider = AIProvider(rawValue: providerRaw) ?? .none
        return AIConfigSnapshot(
            provider: provider,
            geminiAPIKey: (d.string(forKey: Keys.geminiAPIKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            geminiModel: (d.string(forKey: Keys.geminiModelName) ?? "gemini-3.5-flash").trimmingCharacters(in: .whitespacesAndNewlines),
            deepseekAPIKey: (d.string(forKey: Keys.deepseekAPIKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            deepseekModel: (d.string(forKey: Keys.deepseekModelName) ?? "deepseek-flash").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

struct AIConfigSnapshot: Sendable {
    let provider: AIProvider
    let geminiAPIKey: String
    let geminiModel: String
    let deepseekAPIKey: String
    let deepseekModel: String

    var isConfigured: Bool {
        switch provider {
        case .none: return false
        case .gemini: return !geminiAPIKey.isEmpty
        case .deepseek: return !deepseekAPIKey.isEmpty
        }
    }
}
