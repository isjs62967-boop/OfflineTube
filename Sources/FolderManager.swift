import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FolderManager: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var selectedFolderURL: URL?
    @Published var isScanning: Bool = false
    @Published var statusMessage: String?

    private let bookmarkKey = "OfflineTube.SelectedFolderBookmarkData"
    private let supportedExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private var activeSecurityScopedURL: URL?
    private var metadataHydrationTask: Task<Void, Never>?

    var channels: [ChannelSummary] {
        let grouped = Dictionary(grouping: videos, by: { $0.authorName })
        return grouped.map { authorName, items in
            ChannelSummary(
                authorName: authorName,
                authorURL: items.compactMap(\.authorURL).first,
                videoCount: items.count
            )
        }
        .sorted { lhs, rhs in
            if lhs.videoCount != rhs.videoCount {
                return lhs.videoCount > rhs.videoCount
            }
            return lhs.authorName.localizedCaseInsensitiveCompare(rhs.authorName) == .orderedAscending
        }
    }

    init() {
        restoreSavedFolder()
    }

    deinit {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Bookmark Persistence

    func selectFolder(_ url: URL) {
        stopCurrentSecurityScope()

        let started = url.startAccessingSecurityScopedResource()
        if started {
            activeSecurityScopedURL = url
        }

        do {
            let bookmarkData = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmarkData, forKey: bookmarkKey)
            selectedFolderURL = url
            statusMessage = nil
        } catch {
            selectedFolderURL = url
            statusMessage = "Папка выбрана, но доступ не удалось сохранить на будущее."
        }

        Task {
            await scanFolder(shuffleOnComplete: true)
        }
    }

    func restoreSavedFolder() {
        guard let bookmarkData = UserDefaults.standard.data(forKey: bookmarkKey) else {
            return
        }

        var isStale = false
        do {
            let resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            stopCurrentSecurityScope()
            let started = resolvedURL.startAccessingSecurityScopedResource()
            if started {
                activeSecurityScopedURL = resolvedURL
            }

            if isStale {
                if let refreshed = try? resolvedURL.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
                }
            }

            selectedFolderURL = resolvedURL
            Task {
                await scanFolder(shuffleOnComplete: true)
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            selectedFolderURL = nil
        }
    }

    private func stopCurrentSecurityScope() {
        if let active = activeSecurityScopedURL {
            active.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = nil
        }
    }

    // MARK: - Feed Actions

    func shuffleFeed() {
        withAnimation(.easeInOut(duration: 0.25)) {
            videos.shuffle()
        }
    }

    func videos(for authorName: String) -> [VideoItem] {
        videos.filter { $0.authorName == authorName }
    }

    func randomRecommendations(excluding videoID: String, limit: Int = 15) -> [VideoItem] {
        Array(videos.filter { $0.id != videoID }.shuffled().prefix(limit))
    }

    // MARK: - Folder Scanning & Metadata Hydration

    func refresh() async {
        await scanFolder(shuffleOnComplete: false)
    }

    func scanFolder(shuffleOnComplete: Bool) async {
        guard let folderURL = selectedFolderURL else { return }

        metadataHydrationTask?.cancel()
        isScanning = true
        statusMessage = nil

        let extensions = supportedExtensions
        let scannedResult = await Task.detached(priority: .userInitiated) { () -> (urls: [URL], jsonMap: [String: LocalVideosJSONEntry]) in
            let fm = FileManager.default
            var foundVideos: [URL] = []

            let jsonMap = Self.loadVideosJSON(in: folderURL)

            if let enumerator = fm.enumerator(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                for case let fileURL as URL in enumerator {
                    let ext = fileURL.pathExtension.lowercased()
                    if extensions.contains(ext) {
                        foundVideos.append(fileURL)
                    }
                }
            }

            return (foundVideos, jsonMap)
        }.value

        var initialItems: [VideoItem] = []
        initialItems.reserveCapacity(scannedResult.urls.count)

        for fileURL in scannedResult.urls {
            let fileName = fileURL.lastPathComponent
            let stem = (fileName as NSString).deletingPathExtension
            let parsedYouTubeID = YouTubeIDParser.extractVideoID(from: fileName)

            let jsonEntry = scannedResult.jsonMap[fileName.lowercased()]
                ?? scannedResult.jsonMap[stem.lowercased()]
                ?? (parsedYouTubeID.flatMap { scannedResult.jsonMap[$0.lowercased()] })

            let effectiveYouTubeID = jsonEntry?.resolvedVideoID ?? parsedYouTubeID

            var title = jsonEntry?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty ?? true {
                title = nil
            }
            var authorName = jsonEntry?.resolvedAuthor
            var authorURL = jsonEntry?.resolvedAuthorURL
            var thumbnailLocalPath: String?

            // Check optional local thumbnail referenced in videos.json
            if let jsonThumb = jsonEntry?.thumbnail, !jsonThumb.isEmpty {
                let candidateURL = folderURL.appendingPathComponent(jsonThumb)
                if FileManager.default.fileExists(atPath: candidateURL.path) {
                    thumbnailLocalPath = candidateURL.path
                }
            }

            // Immediately apply local offline metadata cache if present
            if let ytID = effectiveYouTubeID,
               let cached = await MetadataCacheManager.shared.cachedMetadata(for: ytID) {
                if title == nil || title == ytID {
                    title = cached.title
                }
                if authorName == nil {
                    authorName = cached.authorName
                }
                if authorURL == nil {
                    authorURL = cached.authorURL
                }
                if thumbnailLocalPath == nil,
                   let cachedThumb = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName) {
                    thumbnailLocalPath = cachedThumb
                }
            }

            // Fallback to previously generated local frame thumbnail if still missing
            if thumbnailLocalPath == nil {
                thumbnailLocalPath = await MetadataCacheManager.shared.localGeneratedThumbnailPath(forVideoKey: fileName)
            }

            let resolvedTitle = title ?? YouTubeIDParser.fallbackTitle(from: fileName)
            let resolvedAuthor = authorName ?? "Локальные видео"

            let item = VideoItem(
                id: fileURL.path,
                fileURL: fileURL,
                fileName: fileName,
                youtubeID: effectiveYouTubeID,
                title: resolvedTitle,
                authorName: resolvedAuthor,
                authorURL: authorURL,
                thumbnailLocalPath: thumbnailLocalPath,
                durationSeconds: nil
            )
            initialItems.append(item)
        }

        if shuffleOnComplete {
            initialItems.shuffle()
        }

        videos = initialItems
        isScanning = false

        // Asynchronously enrich metadata (online YouTube oEmbed + thumbnails when connected, plus local durations/frames)
        let itemsToEnrich = initialItems
        metadataHydrationTask = Task { [weak self] in
            guard let self else { return }
            await self.hydrateMetadata(for: itemsToEnrich)
        }
    }

    private func hydrateMetadata(for items: [VideoItem]) async {
        for item in items {
            if Task.isCancelled { return }

            var updatedTitle = item.title
            var updatedAuthor = item.authorName
            var updatedAuthorURL = item.authorURL
            var updatedThumbPath = item.thumbnailLocalPath
            var updatedDuration = item.durationSeconds

            // 1. Fetch YouTube oEmbed + hqdefault.jpg if online & has YouTube ID
            if let ytID = item.youtubeID {
                if let cached = await MetadataCacheManager.shared.fetchAndCacheYouTubeMetadata(youtubeID: ytID) {
                    if !cached.title.isEmpty {
                        updatedTitle = cached.title
                    }
                    if !cached.authorName.isEmpty {
                        updatedAuthor = cached.authorName
                    }
                    if let url = cached.authorURL {
                        updatedAuthorURL = url
                    }
                    if let thumbPath = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName) {
                        updatedThumbPath = thumbPath
                    }
                }
            }

            // 2. Always compute local duration, and generate a local frame thumbnail if no YouTube/custom thumbnail exists
            if updatedThumbPath == nil || updatedDuration == nil {
                let localInfo = await MetadataCacheManager.shared.generateLocalThumbnailIfNeeded(
                    for: item.fileURL,
                    key: item.fileName
                )
                if updatedThumbPath == nil {
                    updatedThumbPath = localInfo.thumbnailPath
                }
                if updatedDuration == nil {
                    updatedDuration = localInfo.duration
                }
            }

            if Task.isCancelled { return }

            if let index = videos.firstIndex(where: { $0.id == item.id }) {
                var current = videos[index]
                let changed =
                    current.title != updatedTitle ||
                    current.authorName != updatedAuthor ||
                    current.authorURL != updatedAuthorURL ||
                    current.thumbnailLocalPath != updatedThumbPath ||
                    current.durationSeconds != updatedDuration

                if changed {
                    current.title = updatedTitle
                    current.authorName = updatedAuthor
                    current.authorURL = updatedAuthorURL
                    current.thumbnailLocalPath = updatedThumbPath
                    current.durationSeconds = updatedDuration
                    videos[index] = current
                }
            }
        }
    }

    // MARK: - videos.json Loader

    nonisolated private static func loadVideosJSON(in folderURL: URL) -> [String: LocalVideosJSONEntry] {
        let jsonURL = folderURL.appendingPathComponent("videos.json")
        guard let data = try? Data(contentsOf: jsonURL) else {
            return [:]
        }

        var map: [String: LocalVideosJSONEntry] = [:]

        // Format A: Array of entries
        if let array = try? JSONDecoder().decode([LocalVideosJSONEntry].self, from: data) {
            for entry in array {
                if let fileKey = entry.resolvedFileKey {
                    map[fileKey.lowercased()] = entry
                    let stem = (fileKey as NSString).deletingPathExtension
                    if !stem.isEmpty {
                        map[stem.lowercased()] = entry
                    }
                }
                if let idKey = entry.resolvedVideoID {
                    map[idKey.lowercased()] = entry
                }
            }
            return map
        }

        // Format B: Dictionary keyed by filename or YouTube ID
        if let dict = try? JSONDecoder().decode([String: LocalVideosJSONEntry].self, from: data) {
            for (key, entry) in dict {
                map[key.lowercased()] = entry
                let stem = (key as NSString).deletingPathExtension
                if !stem.isEmpty {
                    map[stem.lowercased()] = entry
                }
            }
            return map
        }

        return map
    }
}

// MARK: - UIDocumentPickerViewController Wrapper

struct FolderPickerView: UIViewControllerRepresentable {
    let onFolderPicked: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFolderPicked: onFolderPicked)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFolderPicked: (URL) -> Void

        init(onFolderPicked: @escaping (URL) -> Void) {
            self.onFolderPicked = onFolderPicked
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onFolderPicked(url)
        }
    }
}
