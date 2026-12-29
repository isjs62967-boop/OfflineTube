import AVFoundation
import Foundation
import Network
import Photos
import UIKit

actor MetadataCacheManager {
    static let shared = MetadataCacheManager()

    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let thumbnailsDirectory: URL
    private let metadataFileURL: URL

    private var cache: [String: CachedVideoMetadata] = [:]
    private var inFlightIDs: Set<String> = []
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.offlinetube.network.monitor")
    private var isNetworkAvailable: Bool = false

    private let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private init() {
        let baseCaches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        cacheDirectory = baseCaches.appendingPathComponent("OfflineTubeCache", isDirectory: true)
        thumbnailsDirectory = cacheDirectory.appendingPathComponent("thumbnails", isDirectory: true)
        metadataFileURL = cacheDirectory.appendingPathComponent("metadata_cache.json", isDirectory: false)

        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: metadataFileURL),
           let decoded = try? JSONDecoder().decode([String: CachedVideoMetadata].self, from: data) {
            cache = decoded
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            Task {
                await self?.setNetworkAvailable(online)
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func setNetworkAvailable(_ online: Bool) {
        isNetworkAvailable = online
    }

    func currentNetworkStatus() -> Bool {
        isNetworkAvailable
    }

    // MARK: - Cache Lookup

    func cachedMetadata(for youtubeID: String) -> CachedVideoMetadata? {
        cache[youtubeID]
    }

    func thumbnailPath(forFileName fileName: String?) -> String? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let url = thumbnailsDirectory.appendingPathComponent(fileName)
        return fileManager.fileExists(atPath: url.path) ? url.path : nil
    }

    func localGeneratedThumbnailPath(forVideoKey key: String) -> String? {
        let safeName = sanitizedFileName(key) + ".jpg"
        let url = thumbnailsDirectory.appendingPathComponent(safeName)
        return fileManager.fileExists(atPath: url.path) ? url.path : nil
    }

    // MARK: - Online YouTube Metadata, High-Res Thumbnail, Description & Top Comments

    func fetchAndCacheYouTubeMetadata(youtubeID: String, forceRefresh: Bool = false) async -> CachedVideoMetadata? {
        if !forceRefresh, let existing = cache[youtubeID] {
            let hasThumb = thumbnailPath(forFileName: existing.thumbnailFileName) != nil
            let hasDescription = existing.descriptionText != nil
            let hasCommentsAttempted = existing.comments != nil
            if hasThumb && hasDescription && hasCommentsAttempted {
                return existing
            }
        }

        // Strict offline guard: never attempt network requests when offline
        guard isNetworkAvailable else {
            return cache[youtubeID]
        }

        guard !inFlightIDs.contains(youtubeID) else {
            return cache[youtubeID]
        }
        inFlightIDs.insert(youtubeID)
        defer { inFlightIDs.remove(youtubeID) }

        let watchURLString = YouTubeIDParser.youtubeWatchURL(for: youtubeID)
        var title = cache[youtubeID]?.title ?? youtubeID
        var authorName = cache[youtubeID]?.authorName ?? "YouTube"
        var authorURL = cache[youtubeID]?.authorURL
        var descriptionText = cache[youtubeID]?.descriptionText
        var comments = cache[youtubeID]?.comments ?? []
        var thumbnailFileName = cache[youtubeID]?.thumbnailFileName
        var isHighRes = cache[youtubeID]?.isHighResThumbnail ?? false

        // 1. Parse YouTube watch page (ytInitialPlayerResponse + ytInitialData + Innertube comments)
        if let watchInfo = await fetchWatchPageMetadataAndComments(youtubeID: youtubeID, watchURLString: watchURLString) {
            if let t = watchInfo.title, !t.isEmpty { title = t }
            if let a = watchInfo.authorName, !a.isEmpty { authorName = a }
            if let u = watchInfo.authorURL, !u.isEmpty { authorURL = u }
            if let d = watchInfo.descriptionText { descriptionText = d }
            if !watchInfo.comments.isEmpty || cache[youtubeID]?.comments == nil {
                comments = watchInfo.comments
            }
        }

        // 2. Fallback / supplement via YouTube oEmbed JSON if title or author still generic
        if title == youtubeID || authorName == "YouTube" || authorURL == nil {
            if let oembedURL = URL(string: "https://www.youtube.com/oembed?url=\(watchURLString)&format=json") {
                var request = URLRequest(url: oembedURL)
                request.timeoutInterval = 10
                request.cachePolicy = .reloadIgnoringLocalCacheData

                if let (data, response) = try? await URLSession.shared.data(for: request),
                   let httpResponse = response as? HTTPURLResponse,
                   (200...299).contains(httpResponse.statusCode),
                   let decoded = try? JSONDecoder().decode(YouTubeOEmbedResponse.self, from: data) {
                    if let fetchedTitle = decoded.title?.trimmingCharacters(in: .whitespacesAndNewlines), !fetchedTitle.isEmpty {
                        title = fetchedTitle
                    }
                    if let fetchedAuthor = decoded.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !fetchedAuthor.isEmpty {
                        authorName = fetchedAuthor
                    }
                    if let fetchedAuthorURL = decoded.authorURL?.trimmingCharacters(in: .whitespacesAndNewlines), !fetchedAuthorURL.isEmpty {
                        authorURL = fetchedAuthorURL
                    }
                }
            }
        }

        // 3. Download high-res thumbnail (maxresdefault.jpg -> fallback hqdefault.jpg)
        let expectedThumbFile = "\(youtubeID).jpg"
        let thumbDestination = thumbnailsDirectory.appendingPathComponent(expectedThumbFile)

        if !fileManager.fileExists(atPath: thumbDestination.path) || !isHighRes {
            let thumbCandidates: [(url: String, highRes: Bool)] = [
                ("https://i.ytimg.com/vi/\(youtubeID)/maxresdefault.jpg", true),
                ("https://i.ytimg.com/vi/\(youtubeID)/sddefault.jpg", true),
                ("https://i.ytimg.com/vi/\(youtubeID)/hqdefault.jpg", false)
            ]

            for candidate in thumbCandidates {
                guard let url = URL(string: candidate.url) else { continue }
                var thumbRequest = URLRequest(url: url)
                thumbRequest.timeoutInterval = 12
                if let (imgData, response) = try? await URLSession.shared.data(for: thumbRequest),
                   let httpResponse = response as? HTTPURLResponse,
                   (200...299).contains(httpResponse.statusCode),
                   let image = UIImage(data: imgData),
                   image.size.width >= 320 {
                    try? imgData.write(to: thumbDestination, options: .atomic)
                    thumbnailFileName = expectedThumbFile
                    isHighRes = candidate.highRes
                    break
                }
            }
        } else {
            thumbnailFileName = expectedThumbFile
        }

        let entry = CachedVideoMetadata(
            youtubeID: youtubeID,
            youtubeURL: watchURLString,
            title: title,
            authorName: authorName,
            authorURL: authorURL,
            descriptionText: descriptionText ?? "",
            comments: comments,
            thumbnailFileName: thumbnailFileName,
            isHighResThumbnail: isHighRes,
            updatedAt: Date()
        )

        cache[youtubeID] = entry
        persistCache()
        return entry
    }

    // MARK: - YouTube Watch Page & Innertube Comments Parser

    private struct WatchPageResult {
        var title: String?
        var authorName: String?
        var authorURL: String?
        var descriptionText: String?
        var comments: [VideoComment] = []
    }

    private func fetchWatchPageMetadataAndComments(youtubeID: String, watchURLString: String) async -> WatchPageResult? {
        guard let url = URL(string: watchURLString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 14
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue("CONSENT=YES+cb.20210328-17-p0.en+FX+667; SOCS=CAI", forHTTPHeaderField: "Cookie")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }

        var result = WatchPageResult()

        // Extract ytInitialPlayerResponse for title, author, channelId, description
        if let playerJSON = extractJSONObject(from: html, markers: [
            "var ytInitialPlayerResponse = ",
            "window[\"ytInitialPlayerResponse\"] = ",
            "ytInitialPlayerResponse = "
        ]),
           let playerDict = try? JSONSerialization.jsonObject(with: playerJSON) as? [String: Any],
           let videoDetails = playerDict["videoDetails"] as? [String: Any] {
            if let t = videoDetails["title"] as? String, !t.isEmpty {
                result.title = t
            }
            if let a = videoDetails["author"] as? String, !a.isEmpty {
                result.authorName = a
            }
            if let channelID = videoDetails["channelId"] as? String, !channelID.isEmpty {
                result.authorURL = "https://www.youtube.com/channel/\(channelID)"
            }
            if let desc = videoDetails["shortDescription"] as? String {
                result.descriptionText = desc
            }
        }

        // Extract API key, client version, and comments continuation token from ytInitialData
        let apiKey = extractFirstRegexMatch(in: html, pattern: #""INNERTUBE_API_KEY"\s*:\s*"([^"]+)""#)
        let clientVersion = extractFirstRegexMatch(in: html, pattern: #""INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)""#)
            ?? "2.20250101.00.00"

        if let apiKey,
           let initialDataJSON = extractJSONObject(from: html, markers: [
               "var ytInitialData = ",
               "window[\"ytInitialData\"] = ",
               "ytInitialData = "
           ]),
           let initialDataDict = try? JSONSerialization.jsonObject(with: initialDataJSON) {
            if let token = findCommentsContinuationToken(in: initialDataDict) {
                let topComments = await fetchInnertubeComments(
                    apiKey: apiKey,
                    clientVersion: clientVersion,
                    continuationToken: token
                )
                result.comments = topComments
            }
        }

        return result
    }

    private func fetchInnertubeComments(
        apiKey: String,
        clientVersion: String,
        continuationToken: String
    ) async -> [VideoComment] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/next?key=\(apiKey)") else {
            return []
        }

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": clientVersion,
                    "hl": "ru",
                    "gl": "RU"
                ]
            ],
            "continuation": continuationToken
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return []
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var collected: [VideoComment] = []
        var seenIDs = Set<String>()
        extractComments(from: json, into: &collected, seenIDs: &seenIDs, limit: 15)
        return collected
    }

    private func findCommentsContinuationToken(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            // Pattern A: engagementPanelSectionListRenderer with comment-item-section
            if let section = dict["itemSectionRenderer"] as? [String: Any],
               let sectionID = section["sectionIdentifier"] as? String,
               sectionID.localizedCaseInsensitiveContains("comment") {
                if let token = findFirstContinuationToken(in: section) {
                    return token
                }
            }

            // Pattern B: targetId == "engagement-panel-comments-section"
            if let targetID = dict["targetId"] as? String,
               targetID.localizedCaseInsensitiveContains("comment") {
                if let token = findFirstContinuationToken(in: dict) {
                    return token
                }
            }

            for value in dict.values {
                if let found = findCommentsContinuationToken(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findCommentsContinuationToken(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    private func findFirstContinuationToken(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let command = dict["continuationCommand"] as? [String: Any],
               let token = command["token"] as? String, !token.isEmpty {
                return token
            }
            for value in dict.values {
                if let found = findFirstContinuationToken(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findFirstContinuationToken(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    private func extractComments(
        from node: Any,
        into results: inout [VideoComment],
        seenIDs: inout Set<String>,
        limit: Int
    ) {
        guard results.count < limit else { return }

        if let dict = node as? [String: Any] {
            // Modern YouTube Innertube format: commentEntityPayload
            if let payload = dict["commentEntityPayload"] as? [String: Any] {
                let properties = payload["properties"] as? [String: Any]
                let authorObj = payload["author"] as? [String: Any]
                let toolbar = payload["toolbar"] as? [String: Any]

                let commentID = (properties?["commentId"] as? String) ?? UUID().uuidString
                let contentDict = properties?["content"] as? [String: Any]
                let text = (contentDict?["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let author = (authorObj?["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Пользователь"
                let published = properties?["publishedTime"] as? String
                let likesRaw = (toolbar?["likeCountNotliked"] as? String) ?? (toolbar?["likeCountLiked"] as? String)
                let likes = likesRaw?.trimmingCharacters(in: .whitespacesAndNewlines)

                if !text.isEmpty && !seenIDs.contains(commentID) {
                    seenIDs.insert(commentID)
                    results.append(VideoComment(
                        id: commentID,
                        author: author,
                        text: text,
                        likeCount: (likes?.isEmpty == false) ? likes : nil,
                        publishedTime: published
                    ))
                    return
                }
            }

            // Legacy YouTube Innertube format: commentRenderer
            if let renderer = dict["commentRenderer"] as? [String: Any] {
                let commentID = (renderer["commentId"] as? String) ?? UUID().uuidString
                let author = extractYouTubeText(from: renderer["authorText"]) ?? "Пользователь"
                let text = extractYouTubeText(from: renderer["contentText"]) ?? ""
                let likes = extractYouTubeText(from: renderer["voteCount"])
                let published = extractYouTubeText(from: renderer["publishedTimeText"])

                if !text.isEmpty && !seenIDs.contains(commentID) {
                    seenIDs.insert(commentID)
                    results.append(VideoComment(
                        id: commentID,
                        author: author,
                        text: text,
                        likeCount: likes,
                        publishedTime: published
                    ))
                    return
                }
            }

            for value in dict.values {
                extractComments(from: value, into: &results, seenIDs: &seenIDs, limit: limit)
                if results.count >= limit { return }
            }
        } else if let array = node as? [Any] {
            for element in array {
                extractComments(from: element, into: &results, seenIDs: &seenIDs, limit: limit)
                if results.count >= limit { return }
            }
        }
    }

    private func extractYouTubeText(from value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String {
            let trimmed = simple.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let runs = dict["runs"] as? [[String: Any]] {
            let combined = runs.compactMap { $0["text"] as? String }.joined()
            let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func extractJSONObject(from html: String, markers: [String]) -> Data? {
        for marker in markers {
            guard let markerRange = html.range(of: marker) else { continue }
            var index = markerRange.upperBound
            while index < html.endIndex && html[index].isWhitespace {
                index = html.index(after: index)
            }
            guard index < html.endIndex, html[index] == "{" else { continue }

            var depth = 0
            var inString = false
            var isEscaped = false
            var cursor = index

            while cursor < html.endIndex {
                let ch = html[cursor]
                if inString {
                    if isEscaped {
                        isEscaped = false
                    } else if ch == "\\" {
                        isEscaped = true
                    } else if ch == "\"" {
                        inString = false
                    }
                } else {
                    if ch == "\"" {
                        inString = true
                    } else if ch == "{" {
                        depth += 1
                    } else if ch == "}" {
                        depth -= 1
                        if depth == 0 {
                            let endIndex = html.index(after: cursor)
                            let slice = html[index..<endIndex]
                            return Data(slice.utf8)
                        }
                    }
                }
                cursor = html.index(after: cursor)
            }
        }
        return nil
    }

    private func extractFirstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[valueRange])
    }

    // MARK: - Offline Local Video Thumbnail Generation (File URL & PHAsset)

    func generateLocalThumbnailIfNeeded(for fileURL: URL, key: String) async -> (thumbnailPath: String?, duration: Double?) {
        let asset = AVURLAsset(url: fileURL)
        var durationSeconds: Double?
        if let duration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 {
                durationSeconds = secs
            }
        }

        let safeName = sanitizedFileName(key) + ".jpg"
        let destination = thumbnailsDirectory.appendingPathComponent(safeName)
        if fileManager.fileExists(atPath: destination.path) {
            return (destination.path, durationSeconds)
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)

        let captureSecond = min(max((durationSeconds ?? 2.0) * 0.15, 1.0), 10.0)
        let time = CMTime(seconds: captureSecond, preferredTimescale: 600)

        let generatedPath: String? = await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                if let cgImage {
                    let uiImage = UIImage(cgImage: cgImage)
                    if let jpegData = uiImage.jpegData(compressionQuality: 0.78) {
                        try? jpegData.write(to: destination, options: .atomic)
                        continuation.resume(returning: destination.path)
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }

        return (generatedPath, durationSeconds)
    }

    func generatePhotoAssetThumbnailIfNeeded(localIdentifier: String, key: String) async -> (thumbnailPath: String?, duration: Double?) {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            return (nil, nil)
        }

        let durationSeconds = asset.duration > 0 ? asset.duration : nil
        let safeName = sanitizedFileName(key) + ".jpg"
        let destination = thumbnailsDirectory.appendingPathComponent(safeName)
        if fileManager.fileExists(atPath: destination.path) {
            return (destination.path, durationSeconds)
        }

        let generatedPath: String? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false

            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 640, height: 360),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                guard !resumed else { return }
                resumed = true

                if let image, let jpegData = image.jpegData(compressionQuality: 0.8) {
                    try? jpegData.write(to: destination, options: .atomic)
                    continuation.resume(returning: destination.path)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }

        return (generatedPath, durationSeconds)
    }

    // MARK: - Persistence

    private func persistCache() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cache) {
            try? data.write(to: metadataFileURL, options: .atomic)
        }
    }

    private func sanitizedFileName(_ input: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = input.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(scalars)
        return String(result.prefix(80))
    }
}
