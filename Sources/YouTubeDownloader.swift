import AVFoundation
import Foundation
import Photos
import SwiftUI
import UIKit

// MARK: - Download Models

enum DownloadStreamKind: Hashable {
    case progressiveMP4(url: URL, contentLength: Int64?)
    case adaptiveMuxMP4(videoURL: URL, audioURL: URL, totalContentLength: Int64?)
    case hlsExport(manifestURL: URL)
}

struct DownloadStreamOption: Identifiable, Hashable {
    let id: String
    let label: String
    let detail: String
    let height: Int
    let kind: DownloadStreamKind
}

struct YouTubeDownloadPreview {
    let videoID: String
    let title: String
    let authorName: String
    let durationSeconds: Double?
    let thumbnailURL: URL?
    let options: [DownloadStreamOption]
}

enum YouTubeDownloadError: LocalizedError {
    case invalidYouTubeLink
    case streamUnavailable(reason: String)
    case downloadFailed(reason: String)
    case muxExportFailed(reason: String)

    var errorDescription: String? {
        switch self {
        case .invalidYouTubeLink:
            return "Не удалось распознать ссылку или ID видео YouTube."
        case .streamUnavailable(let reason):
            return "YouTube не выдал прямой видеопоток: \(reason)"
        case .downloadFailed(let reason):
            return "Ошибка скачивания: \(reason)"
        case .muxExportFailed(let reason):
            return "Не удалось собрать MP4-файл: \(reason)"
        }
    }
}

// MARK: - Fast Native URLSession Download Delegate

private final class FileDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private let destinationURL: URL
    private var finished = false

    init(destinationURL: URL, onProgress: @escaping (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(request: URLRequest) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 1800
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let task = session.downloadTask(with: request)
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        finished = true

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            continuation?.resume(throwing: YouTubeDownloadError.downloadFailed(reason: "HTTP \(http.statusCode)"))
            continuation = nil
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            continuation?.resume(returning: destinationURL)
            continuation = nil
        } catch {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished, let error else { return }
        finished = true
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

// MARK: - YouTube Downloader Manager

@MainActor
final class YouTubeDownloader: ObservableObject {
    static let shared = YouTubeDownloader()

    @Published var isFetchingInfo: Bool = false
    @Published var isDownloading: Bool = false
    @Published var progress: Double = 0
    @Published var statusText: String = ""
    @Published var errorMessage: String?
    @Published var lastCompletedFileURL: URL?

    nonisolated static var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = docs.appendingPathComponent("OfflineTubeDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private struct InnertubeClientProfile {
        let name: String
        let version: String
        let userAgent: String
        let clientBody: [String: Any]
    }

    private var clientProfiles: [InnertubeClientProfile] {
        [
            InnertubeClientProfile(
                name: "IOS",
                version: "20.10.4",
                userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_1 like Mac OS X;)",
                clientBody: [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.1.22D72",
                    "hl": "ru",
                    "gl": "RU"
                ]
            ),
            InnertubeClientProfile(
                name: "ANDROID_VR",
                version: "1.60.19",
                userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                clientBody: [
                    "clientName": "ANDROID_VR",
                    "clientVersion": "1.60.19",
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "osName": "Android",
                    "osVersion": "12L",
                    "hl": "ru",
                    "gl": "RU"
                ]
            ),
            InnertubeClientProfile(
                name: "ANDROID",
                version: "19.29.37",
                userAgent: "com.google.android.youtube/19.29.37 (Linux; U; Android 14) gzip",
                clientBody: [
                    "clientName": "ANDROID",
                    "clientVersion": "19.29.37",
                    "androidSdkVersion": 34,
                    "osName": "Android",
                    "osVersion": "14",
                    "hl": "ru",
                    "gl": "RU"
                ]
            ),
            InnertubeClientProfile(
                name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                version: "2.0",
                userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                clientBody: [
                    "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                    "clientVersion": "2.0",
                    "hl": "ru",
                    "gl": "RU"
                ]
            )
        ]
    }

    // MARK: - Step 1: Fetch Available Streams & Video Preview

    func fetchPreview(for userInput: String) async throws -> YouTubeDownloadPreview {
        guard let videoID = YouTubeIDParser.extractVideoIDFromUserInput(userInput) else {
            throw YouTubeDownloadError.invalidYouTubeLink
        }

        isFetchingInfo = true
        errorMessage = nil
        defer { isFetchingInfo = false }

        var resolvedTitle: String?
        var resolvedAuthor: String?
        var resolvedDuration: Double?
        var options: [DownloadStreamOption] = []
        var lastPlayabilityReason = "Видео недоступно для скачивания"

        for profile in clientProfiles {
            guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
                continue
            }

            let payload: [String: Any] = [
                "context": [
                    "client": profile.clientBody
                ],
                "videoId": videoID,
                "contentCheckOk": true,
                "racyCheckOk": true
            ]

            guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else { continue }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")

            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let videoDetails = json["videoDetails"] as? [String: Any] {
                if resolvedTitle == nil, let t = videoDetails["title"] as? String, !t.isEmpty {
                    resolvedTitle = t
                }
                if resolvedAuthor == nil, let a = videoDetails["author"] as? String, !a.isEmpty {
                    resolvedAuthor = a
                }
                if resolvedDuration == nil,
                   let lenStr = videoDetails["lengthSeconds"] as? String,
                   let secs = Double(lenStr), secs > 0 {
                    resolvedDuration = secs
                }
            }

            if let playability = json["playabilityStatus"] as? [String: Any],
               let reason = playability["reason"] as? String, !reason.isEmpty {
                lastPlayabilityReason = reason
            }

            guard let streamingData = json["streamingData"] as? [String: Any] else {
                continue
            }

            let extracted = parseStreamOptions(from: streamingData)
            if !extracted.isEmpty {
                options = extracted
                break
            }
        }

        if options.isEmpty {
            throw YouTubeDownloadError.streamUnavailable(reason: lastPlayabilityReason)
        }

        let thumbURL = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
        return YouTubeDownloadPreview(
            videoID: videoID,
            title: resolvedTitle ?? videoID,
            authorName: resolvedAuthor ?? "YouTube",
            durationSeconds: resolvedDuration,
            thumbnailURL: thumbURL,
            options: options
        )
    }

    private func parseStreamOptions(from streamingData: [String: Any]) -> [DownloadStreamOption] {
        var results: [DownloadStreamOption] = []
        var seenLabels = Set<String>()

        // 1. Progressive MP4 streams (audio + video already combined — fastest & most reliable)
        if let formats = streamingData["formats"] as? [[String: Any]] {
            for fmt in formats {
                guard let urlStr = fmt["url"] as? String,
                      let streamURL = URL(string: urlStr),
                      let mime = fmt["mimeType"] as? String,
                      mime.lowercased().contains("video/mp4") else { continue }

                let height = (fmt["height"] as? Int) ?? 360
                let qualityLabel = (fmt["qualityLabel"] as? String) ?? "\(height)p"
                let length = (fmt["contentLength"] as? String).flatMap(Int64.init)
                let sizeHint = length.map { FormattingHelper.formatFileSize($0) } ?? "MP4"
                let label = "\(qualityLabel) (MP4)"

                if !seenLabels.contains(label) {
                    seenLabels.insert(label)
                    results.append(DownloadStreamOption(
                        id: "prog-\(height)-\(qualityLabel)",
                        label: label,
                        detail: sizeHint,
                        height: height,
                        kind: .progressiveMP4(url: streamURL, contentLength: length)
                    ))
                }
            }
        }

        // 2. Adaptive MP4 (HD video + m4a audio muxed natively on iPhone via AVMutableComposition)
        if let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] {
            let audioStreams = adaptive.compactMap { fmt -> (url: URL, bitrate: Int, length: Int64?)? in
                guard let urlStr = fmt["url"] as? String,
                      let url = URL(string: urlStr),
                      let mime = fmt["mimeType"] as? String,
                      mime.lowercased().contains("audio/mp4") else { return nil }
                let bitrate = (fmt["bitrate"] as? Int) ?? 0
                let length = (fmt["contentLength"] as? String).flatMap(Int64.init)
                return (url, bitrate, length)
            }.sorted { $0.bitrate > $1.bitrate }

            if let bestAudio = audioStreams.first {
                let videoStreams = adaptive.compactMap { fmt -> (url: URL, height: Int, label: String, length: Int64?)? in
                    guard let urlStr = fmt["url"] as? String,
                          let url = URL(string: urlStr),
                          let mime = fmt["mimeType"] as? String,
                          mime.lowercased().contains("video/mp4"),
                          mime.lowercased().contains("avc1") else { return nil }
                    let height = (fmt["height"] as? Int) ?? 0
                    guard height >= 480 && height <= 1080 else { return nil }
                    let qLabel = (fmt["qualityLabel"] as? String) ?? "\(height)p"
                    let length = (fmt["contentLength"] as? String).flatMap(Int64.init)
                    return (url, height, qLabel, length)
                }.sorted { $0.height > $1.height }

                for v in videoStreams {
                    let label = "\(v.label) HD (MP4)"
                    guard !seenLabels.contains(label) else { continue }
                    seenLabels.insert(label)

                    let totalBytes: Int64? = {
                        if let vl = v.length, let al = bestAudio.length { return vl + al }
                        return v.length
                    }()
                    let sizeHint = totalBytes.map { FormattingHelper.formatFileSize($0) } ?? "HD MP4"
                    results.append(DownloadStreamOption(
                        id: "adapt-\(v.height)-\(v.label)",
                        label: label,
                        detail: sizeHint,
                        height: v.height + 1,
                        kind: .adaptiveMuxMP4(videoURL: v.url, audioURL: bestAudio.url, totalContentLength: totalBytes)
                    ))
                }
            }
        }

        // 3. HLS manifest fallback (common on IOS client)
        if let hlsStr = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsStr) {
            results.append(DownloadStreamOption(
                id: "hls-auto",
                label: "Авто HLS → MP4",
                detail: "Потоковый экспорт",
                height: 720,
                kind: .hlsExport(manifestURL: hlsURL)
            ))
        }

        return results.sorted { $0.height > $1.height }
    }

    // MARK: - Step 2: Download Video & Cache Full Metadata

    func download(
        preview: YouTubeDownloadPreview,
        option: DownloadStreamOption,
        saveCopyToPhotoLibrary: Bool
    ) async throws -> URL {
        isDownloading = true
        progress = 0
        errorMessage = nil
        lastCompletedFileURL = nil
        statusText = "Подготовка загрузки..."

        defer {
            isDownloading = false
        }

        let destinationURL = Self.downloadsDirectory.appendingPathComponent("\(preview.videoID).mp4")

        do {
            switch option.kind {
            case .progressiveMP4(let streamURL, let expectedLength):
                statusText = "Скачивание видео..."
                try await downloadDirectFile(
                    from: streamURL,
                    to: destinationURL,
                    expectedBytes: expectedLength,
                    progressRange: 0.0...0.92
                )

            case .adaptiveMuxMP4(let videoURL, let audioURL, _):
                let tempVideo = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ot_v_\(UUID().uuidString).mp4")
                let tempAudio = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ot_a_\(UUID().uuidString).m4a")
                defer {
                    try? FileManager.default.removeItem(at: tempVideo)
                    try? FileManager.default.removeItem(at: tempAudio)
                }

                statusText = "Скачивание видеодорожки..."
                try await downloadDirectFile(from: videoURL, to: tempVideo, expectedBytes: nil, progressRange: 0.0...0.65)

                statusText = "Скачивание аудиодорожки..."
                try await downloadDirectFile(from: audioURL, to: tempAudio, expectedBytes: nil, progressRange: 0.65...0.82)

                statusText = "Сборка MP4 (видео + звук)..."
                progress = 0.85
                try await muxVideoAndAudio(videoURL: tempVideo, audioURL: tempAudio, outputURL: destinationURL)
                progress = 0.94

            case .hlsExport(let manifestURL):
                statusText = "Экспорт HLS в MP4..."
                progress = 0.25
                try await exportHLSToMP4(manifestURL: manifestURL, outputURL: destinationURL)
                progress = 0.94
            }

            // Cache high-res thumbnail, title, author, description & top comments immediately
            statusText = "Сохранение обложки, описания и комментариев..."
            _ = await MetadataCacheManager.shared.fetchAndCacheYouTubeMetadata(
                youtubeID: preview.videoID,
                forceRefresh: true
            )

            // Optionally also save a copy into the iPhone Photos Gallery
            if saveCopyToPhotoLibrary {
                statusText = "Сохранение копии в Галерею..."
                let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                if auth == .authorized || auth == .limited {
                    try? await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: destinationURL)
                    }
                }
            }

            progress = 1.0
            statusText = "Готово! Видео добавлено в офлайн-библиотеку."
            lastCompletedFileURL = destinationURL
            return destinationURL
        } catch {
            errorMessage = error.localizedDescription
            statusText = ""
            throw error
        }
    }

    private func downloadDirectFile(
        from remoteURL: URL,
        to destinationURL: URL,
        expectedBytes: Int64?,
        progressRange: ClosedRange<Double>
    ) async throws {
        var request = URLRequest(url: remoteURL)
        request.setValue(
            "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_1 like Mac OS X;)",
            forHTTPHeaderField: "User-Agent"
        )

        let delegate = FileDownloadDelegate(destinationURL: destinationURL) { [weak self] written, total in
            let denominator = total > 0 ? total : (expectedBytes ?? 0)
            let fraction: Double = denominator > 0 ? min(1.0, Double(written) / Double(denominator)) : 0
            let scaled = progressRange.lowerBound + fraction * (progressRange.upperBound - progressRange.lowerBound)
            let writtenStr = FormattingHelper.formatFileSize(written)
            let totalStr = denominator > 0 ? " / \(FormattingHelper.formatFileSize(denominator))" : ""
            let pct = denominator > 0 ? " (\(Int(fraction * 100))%)" : ""

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progress = scaled
                self.statusText = "Скачивание: \(writtenStr)\(totalStr)\(pct)"
            }
        }

        _ = try await delegate.start(request: request)
    }

    private func muxVideoAndAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        let videoDuration = try await videoAsset.load(.duration)

        guard let sourceVideoTrack = videoTracks.first,
              let compVideoTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
              ) else {
            throw YouTubeDownloadError.muxExportFailed(reason: "Не найдена видеодорожка")
        }

        try compVideoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: videoDuration),
            of: sourceVideoTrack,
            at: .zero
        )
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        compVideoTrack.preferredTransform = preferredTransform

        if let sourceAudioTrack = audioTracks.first,
           let compAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            let audioDuration = try await audioAsset.load(.duration)
            let minDuration = CMTimeMinimum(videoDuration, audioDuration)
            try compAudioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: minDuration),
                of: sourceAudioTrack,
                at: .zero
            )
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw YouTubeDownloadError.muxExportFailed(reason: "Не удалось создать AVAssetExportSession")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { continuation in
            exporter.exportAsynchronously {
                continuation.resume()
            }
        }

        if exporter.status != .completed {
            throw YouTubeDownloadError.muxExportFailed(
                reason: exporter.error?.localizedDescription ?? "Неизвестная ошибка экспорта"
            )
        }
    }

    private func exportHLSToMP4(manifestURL: URL, outputURL: URL) async throws {
        let asset = AVURLAsset(url: manifestURL)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw YouTubeDownloadError.muxExportFailed(reason: "Экспорт HLS недоступен")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { continuation in
            exporter.exportAsynchronously {
                continuation.resume()
            }
        }

        if exporter.status != .completed {
            throw YouTubeDownloadError.muxExportFailed(
                reason: exporter.error?.localizedDescription ?? "Ошибка экспорта HLS"
            )
        }
    }
}

// MARK: - Download Video Sheet UI

struct DownloadVideoSheetView: View {
    @ObservedObject private var downloader = YouTubeDownloader.shared
    @Environment(\.dismiss) private var dismiss

    let onDownloadCompleted: () -> Void

    @State private var urlInput: String = ""
    @State private var preview: YouTubeDownloadPreview?
    @State private var selectedOptionID: String = ""
    @State private var saveToGallery: Bool = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            ZStack {
                OfflineTubeTheme.background
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // Link input field
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Ссылка на YouTube видео")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(OfflineTubeTheme.secondaryText)

                            HStack(spacing: 8) {
                                TextField("https://youtu.be/... или watch?v=...", text: $urlInput)
                                    .foregroundColor(.white)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .keyboardType(.URL)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 12)
                                    .background(OfflineTubeTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                Button {
                                    if let pasted = UIPasteboard.general.string {
                                        urlInput = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                    }
                                } label: {
                                    Image(systemName: "doc.on.clipboard")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(12)
                                        .background(OfflineTubeTheme.surface)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .accessibilityLabel("Вставить из буфера")
                            }

                            Button {
                                Task { await loadPreview() }
                            } label: {
                                HStack {
                                    if downloader.isFetchingInfo {
                                        ProgressView()
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "magnifyingglass")
                                    }
                                    Text(downloader.isFetchingInfo ? "Поиск видео..." : "Найти видео")
                                        .fontWeight(.semibold)
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            ? OfflineTubeTheme.surface
                                            : OfflineTubeTheme.accentRed)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloader.isFetchingInfo || downloader.isDownloading)
                        }

                        if let err = localError ?? downloader.errorMessage {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(err)
                                    .font(.footnote)
                                    .foregroundColor(.orange)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        // Preview Card + Quality Picker + Download Button
                        if let preview {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .top, spacing: 12) {
                                    AsyncImage(url: preview.thumbnailURL) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image
                                                .resizable()
                                                .scaledToFill()
                                        default:
                                            ZStack {
                                                Color.black.opacity(0.4)
                                                Image(systemName: "play.rectangle.fill")
                                                    .foregroundColor(.white.opacity(0.4))
                                            }
                                        }
                                    }
                                    .frame(width: 128, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(preview.title)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(.white)
                                            .lineLimit(2)

                                        Text(preview.authorName)
                                            .font(.caption)
                                            .foregroundColor(OfflineTubeTheme.secondaryText)
                                            .lineLimit(1)

                                        if let dur = FormattingHelper.formatDuration(preview.durationSeconds) {
                                            Text(dur)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundColor(OfflineTubeTheme.secondaryText)
                                        }
                                    }
                                }

                                Divider()
                                    .background(Color.white.opacity(0.12))

                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Качество загрузки")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(OfflineTubeTheme.secondaryText)

                                    ForEach(preview.options) { opt in
                                        Button {
                                            selectedOptionID = opt.id
                                        } label: {
                                            HStack {
                                                Image(systemName: selectedOptionID == opt.id
                                                      ? "checkmark.circle.fill"
                                                      : "circle")
                                                    .foregroundColor(selectedOptionID == opt.id
                                                                     ? OfflineTubeTheme.accentRed
                                                                     : OfflineTubeTheme.secondaryText)
                                                Text(opt.label)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundColor(.white)
                                                Spacer()
                                                Text(opt.detail)
                                                    .font(.caption)
                                                    .foregroundColor(OfflineTubeTheme.secondaryText)
                                            }
                                            .padding(10)
                                            .background(Color.black.opacity(0.28))
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(downloader.isDownloading)
                                    }
                                }

                                Toggle(isOn: $saveToGallery) {
                                    Label("Также сохранить копию в Галерею", systemImage: "photo.badge.plus")
                                        .font(.subheadline)
                                        .foregroundColor(.white)
                                }
                                .tint(OfflineTubeTheme.accentRed)
                                .disabled(downloader.isDownloading)

                                if downloader.isDownloading || downloader.progress > 0 {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ProgressView(value: downloader.progress, total: 1.0)
                                            .tint(OfflineTubeTheme.accentRed)
                                        Text(downloader.statusText)
                                            .font(.caption)
                                            .foregroundColor(OfflineTubeTheme.secondaryText)
                                    }
                                }

                                Button {
                                    Task { await startDownload(preview: preview) }
                                } label: {
                                    HStack {
                                        Image(systemName: downloader.isDownloading
                                              ? "arrow.down.circle"
                                              : "arrow.down.to.line.circle.fill")
                                        Text(downloader.isDownloading ? "Идёт загрузка..." : "Скачать для офлайн-просмотра")
                                            .fontWeight(.bold)
                                    }
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(downloader.isDownloading
                                                ? Color.gray.opacity(0.4)
                                                : OfflineTubeTheme.accentRed)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .disabled(downloader.isDownloading || preview.options.isEmpty)
                            }
                            .padding(14)
                            .background(OfflineTubeTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Скачать с YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Закрыть") {
                        dismiss()
                    }
                    .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func loadPreview() async {
        localError = nil
        preview = nil
        do {
            let result = try await downloader.fetchPreview(for: urlInput)
            preview = result
            selectedOptionID = result.options.first?.id ?? ""
        } catch {
            localError = error.localizedDescription
        }
    }

    private func startDownload(preview: YouTubeDownloadPreview) async {
        localError = nil
        guard let selected = preview.options.first(where: { $0.id == selectedOptionID }) ?? preview.options.first else {
            return
        }
        do {
            _ = try await downloader.download(
                preview: preview,
                option: selected,
                saveCopyToPhotoLibrary: saveToGallery
            )
            onDownloadCompleted()
        } catch {
            localError = error.localizedDescription
        }
    }
}
