import AVFoundation
import Foundation
import Network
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

    // MARK: - Online YouTube Metadata & Thumbnail Fetch

    func fetchAndCacheYouTubeMetadata(youtubeID: String) async -> CachedVideoMetadata? {
        if let existing = cache[youtubeID] {
            // If metadata exists and thumbnail is already cached locally, return immediately without network
            if let thumb = existing.thumbnailFileName, thumbnailPath(forFileName: thumb) != nil {
                return existing
            }
        }

        // Strict offline check: do not attempt network requests when offline
        guard isNetworkAvailable else {
            return cache[youtubeID]
        }

        // Prevent duplicate concurrent requests for the same ID
        guard !inFlightIDs.contains(youtubeID) else {
            return cache[youtubeID]
        }
        inFlightIDs.insert(youtubeID)
        defer { inFlightIDs.remove(youtubeID) }

        var title = cache[youtubeID]?.title ?? youtubeID
        var authorName = cache[youtubeID]?.authorName ?? "YouTube"
        var authorURL = cache[youtubeID]?.authorURL
        var thumbnailFileName = cache[youtubeID]?.thumbnailFileName

        // 1. Fetch oEmbed JSON
        if let oembedURL = URL(string: "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=\(youtubeID)&format=json") {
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

        // 2. Download hqdefault.jpg thumbnail if not yet cached
        let expectedThumbFile = "\(youtubeID).jpg"
        let thumbDestination = thumbnailsDirectory.appendingPathComponent(expectedThumbFile)

        if fileManager.fileExists(atPath: thumbDestination.path) {
            thumbnailFileName = expectedThumbFile
        } else if let thumbURL = URL(string: "https://i.ytimg.com/vi/\(youtubeID)/hqdefault.jpg") {
            var thumbRequest = URLRequest(url: thumbURL)
            thumbRequest.timeoutInterval = 12
            if let (imgData, response) = try? await URLSession.shared.data(for: thumbRequest),
               let httpResponse = response as? HTTPURLResponse,
               (200...299).contains(httpResponse.statusCode),
               UIImage(data: imgData) != nil {
                try? imgData.write(to: thumbDestination, options: .atomic)
                thumbnailFileName = expectedThumbFile
            }
        }

        let entry = CachedVideoMetadata(
            youtubeID: youtubeID,
            title: title,
            authorName: authorName,
            authorURL: authorURL,
            thumbnailFileName: thumbnailFileName,
            updatedAt: Date()
        )

        cache[youtubeID] = entry
        persistCache()
        return entry
    }

    // MARK: - Offline Local Video Thumbnail Generation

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
