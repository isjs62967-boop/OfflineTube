import AVFoundation
import Foundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private final class PhotoLibraryObserverProxy: NSObject, PHPhotoLibraryChangeObserver {
    var onChange: (() -> Void)?

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { [weak self] in
            self?.onChange?()
        }
    }
}

@MainActor
final class FolderManager: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var selectedFolderURL: URL?
    @Published var importedGalleryRecords: [ImportedGalleryVideoRecord] = []
    @Published var photoAuthorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var isAutoGalleryEnabled: Bool = true
    @Published var isScanning: Bool = false
    @Published var isHydratingMetadata: Bool = false
    @Published var hydrationCompleted: Int = 0
    @Published var hydrationTotal: Int = 0
    @Published var statusMessage: String?

    private let bookmarkKey = "OfflineTube.SelectedFolderBookmarkData"
    private let galleryRecordsKey = "OfflineTube.ImportedGalleryVideos"
    private let supportedExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private var activeSecurityScopedURL: URL?
    private var metadataHydrationTask: Task<Void, Never>?
    private let photoObserver = PhotoLibraryObserverProxy()
    private var isRegisteredPhotoObserver = false
    private var hasPerformedInitialLaunchSync = false

    var isPhotoAccessAuthorized: Bool {
        photoAuthorizationStatus == .authorized || photoAuthorizationStatus == .limited
    }

    var hasInAppDownloads: Bool {
        let dir = YouTubeDownloader.downloadsDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return contents.contains { file in
            supportedExtensions.contains((file as NSString).pathExtension.lowercased())
        }
    }

    var hasAnyContentSource: Bool {
        !videos.isEmpty ||
        hasInAppDownloads ||
        selectedFolderURL != nil ||
        !importedGalleryRecords.isEmpty ||
        (isAutoGalleryEnabled && isPhotoAccessAuthorized)
    }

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
        let defaults = UserDefaults.standard
        self.isAutoGalleryEnabled = defaults.object(forKey: "OfflineTube.Settings.autoLoadAllGalleryVideos") as? Bool ?? true
        loadSavedGalleryRecords()
        restoreSavedFolder(triggerReload: false)

        photoObserver.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isAutoGalleryEnabled, self.isPhotoAccessAuthorized else { return }
                await self.reloadAllSources(shuffleOnComplete: false)
            }
        }
        registerPhotoObserverIfAuthorized()
    }

    deinit {
        if isRegisteredPhotoObserver {
            PHPhotoLibrary.shared().unregisterChangeObserver(photoObserver)
        }
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Automatic Full Gallery Sync (Zero-Copy)

    func autoSyncGalleryOnLaunch(autoLoadEnabled: Bool) async {
        isAutoGalleryEnabled = autoLoadEnabled
        guard !hasPerformedInitialLaunchSync else { return }
        hasPerformedInitialLaunchSync = true

        photoAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        if autoLoadEnabled && photoAuthorizationStatus == .notDetermined {
            let newStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            photoAuthorizationStatus = newStatus
        }

        registerPhotoObserverIfAuthorized()

        if hasAnyContentSource {
            await reloadAllSources(shuffleOnComplete: true)
        }
    }

    func requestGalleryAccessAndLoadAll() async {
        isAutoGalleryEnabled = true
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        photoAuthorizationStatus = status
        registerPhotoObserverIfAuthorized()

        if isPhotoAccessAuthorized {
            statusMessage = nil
            await reloadAllSources(shuffleOnComplete: videos.isEmpty)
        } else {
            statusMessage = "Доступ к Галерее запрещён. Включите его в Настройках iPhone → OfflineTube → Фото."
        }
    }

    func setAutoGalleryEnabled(_ enabled: Bool) {
        isAutoGalleryEnabled = enabled
        Task {
            if enabled && photoAuthorizationStatus == .notDetermined {
                let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                photoAuthorizationStatus = status
            }
            registerPhotoObserverIfAuthorized()
            await reloadAllSources(shuffleOnComplete: videos.isEmpty)
        }
    }

    private func registerPhotoObserverIfAuthorized() {
        guard isPhotoAccessAuthorized, !isRegisteredPhotoObserver else { return }
        PHPhotoLibrary.shared().register(photoObserver)
        isRegisteredPhotoObserver = true
    }

    // MARK: - Manual User Match Override (Fixes Inaccurate Covers/Metadata Permanently Offline)

    func applyManualYouTubeMatch(for video: VideoItem, youtubeID: String) async {
        guard let cached = await MetadataCacheManager.shared.assignManualMatch(
            forFileName: video.fileName,
            youtubeID: youtubeID
        ) else { return }

        let thumbPath = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName)

        if let index = videos.firstIndex(where: { $0.id == video.id }) {
            var current = videos[index]
            current.youtubeID = cached.youtubeID
            if !cached.title.isEmpty { current.title = cached.title }
            if !cached.authorName.isEmpty { current.authorName = cached.authorName }
            current.authorURL = cached.authorURL
            current.descriptionText = cached.descriptionText
            current.comments = cached.comments ?? []
            if let thumbPath { current.thumbnailLocalPath = thumbPath }
            current.needsUserMatch = false
            videos[index] = current
        }
    }

    func markVideoAsLocalOnly(_ video: VideoItem) async {
        await MetadataCacheManager.shared.markAsLocalOnly(forFileName: video.fileName)

        var localThumb: String?
        switch video.source {
        case .localFile(let url):
            localThumb = await MetadataCacheManager.shared.generateLocalThumbnailIfNeeded(for: url, key: video.fileName).thumbnailPath
        case .photoLibrary(let localIdentifier):
            localThumb = await MetadataCacheManager.shared.generatePhotoAssetThumbnailIfNeeded(localIdentifier: localIdentifier, key: localIdentifier).thumbnailPath
        }

        if let index = videos.firstIndex(where: { $0.id == video.id }) {
            var current = videos[index]
            current.youtubeID = nil
            current.title = YouTubeIDParser.fallbackTitle(from: video.fileName)
            current.authorName = video.isFromPhotoLibrary ? "Галерея iPhone" : "Локальные видео"
            current.authorURL = nil
            current.descriptionText = nil
            current.comments = []
            current.thumbnailLocalPath = localThumb
            current.needsUserMatch = false
            videos[index] = current
        }
    }

    // MARK: - Manual Gallery Import (Optional PHPickerViewController)

    func importFromPhotoLibrary(results: [PHPickerResult]) {
        guard !results.isEmpty else { return }

        Task {
            let authStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if authStatus == .notDetermined {
                photoAuthorizationStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            } else {
                photoAuthorizationStatus = authStatus
            }
            registerPhotoObserverIfAuthorized()

            let existingIDs = Set(importedGalleryRecords.map(\.localIdentifier))
            var newlyAdded: [ImportedGalleryVideoRecord] = []
            var missingIdentifierCount = 0

            let assetIDs = results.compactMap(\.assetIdentifier)
            var assetByID: [String: PHAsset] = [:]
            if !assetIDs.isEmpty {
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
                fetchResult.enumerateObjects { asset, _, _ in
                    assetByID[asset.localIdentifier] = asset
                }
            }

            for result in results {
                guard let localIdentifier = result.assetIdentifier, !localIdentifier.isEmpty else {
                    missingIdentifierCount += 1
                    continue
                }
                guard !existingIDs.contains(localIdentifier),
                      !newlyAdded.contains(where: { $0.localIdentifier == localIdentifier }) else {
                    continue
                }

                var originalFilename: String?
                if let asset = assetByID[localIdentifier] {
                    let resources = PHAssetResource.assetResources(for: asset)
                    originalFilename = resources.first?.originalFilename
                        ?? resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo })?.originalFilename
                }

                if originalFilename == nil || originalFilename?.isEmpty == true {
                    if let suggested = result.itemProvider.suggestedName, !suggested.isEmpty {
                        originalFilename = suggested
                    } else {
                        originalFilename = "video_\(localIdentifier.prefix(8)).mp4"
                    }
                }

                let resolvedName = originalFilename ?? "video.mp4"
                let youtubeID = YouTubeIDParser.extractVideoID(from: resolvedName)

                newlyAdded.append(ImportedGalleryVideoRecord(
                    localIdentifier: localIdentifier,
                    originalFilename: resolvedName,
                    youtubeID: youtubeID,
                    addedAt: Date()
                ))
            }

            if !newlyAdded.isEmpty {
                importedGalleryRecords.append(contentsOf: newlyAdded)
                persistGalleryRecords()
                statusMessage = nil
                await reloadAllSources(shuffleOnComplete: false)
            } else if missingIdentifierCount > 0 {
                statusMessage = "Разрешите доступ к Фото в Настройках, чтобы загружать видео из Галереи."
            }
        }
    }

    private func loadSavedGalleryRecords() {
        guard let data = UserDefaults.standard.data(forKey: galleryRecordsKey),
              let decoded = try? JSONDecoder().decode([ImportedGalleryVideoRecord].self, from: data) else {
            return
        }
        importedGalleryRecords = decoded
    }

    private func persistGalleryRecords() {
        if let data = try? JSONEncoder().encode(importedGalleryRecords) {
            UserDefaults.standard.set(data, forKey: galleryRecordsKey)
        }
    }

    // MARK: - Bookmark Persistence (Files Folder)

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
            await reloadAllSources(shuffleOnComplete: true)
        }
    }

    func restoreSavedFolder(triggerReload: Bool = true) {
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
            if triggerReload {
                Task {
                    await reloadAllSources(shuffleOnComplete: true)
                }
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

    // MARK: - Feed Actions & Prioritized Offline Recommendations

    func shuffleFeed() {
        withAnimation(.easeInOut(duration: 0.25)) {
            videos.shuffle()
        }
    }

    func videos(for authorName: String) -> [VideoItem] {
        videos.filter { $0.authorName == authorName }
    }

    func video(withID id: String) -> VideoItem? {
        videos.first(where: { $0.id == id })
    }

    func randomRecommendations(for currentVideo: VideoItem, limit: Int = 15) -> [VideoItem] {
        let others = videos.filter { $0.id != currentVideo.id }
        let sameAuthor = others.filter { $0.authorName == currentVideo.authorName }.shuffled()
        let otherAuthors = others.filter { $0.authorName != currentVideo.authorName }.shuffled()
        return Array((sameAuthor + otherAuthors).prefix(limit))
    }

    // MARK: - Combined Reload (Downloads + Full Gallery + Optional Folder) & Parallel Hydration

    func refresh() async {
        photoAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        registerPhotoObserverIfAuthorized()
        await reloadAllSources(shuffleOnComplete: false)
    }

    func reloadAllSources(shuffleOnComplete: Bool) async {
        metadataHydrationTask?.cancel()
        isScanning = true
        statusMessage = nil

        var combinedItems: [VideoItem] = []

        // 1. Videos downloaded directly inside OfflineTube (Documents/OfflineTubeDownloads)
        let downloadedItems = await buildFolderVideoItems(
            in: YouTubeDownloader.downloadsDirectory,
            defaultAuthor: "Загруженные видео"
        )
        combinedItems.append(contentsOf: downloadedItems)

        // 2. Automatically fetch ALL videos from iPhone Gallery (zero-copy)
        let galleryItems = await buildAllGalleryVideoItems()
        combinedItems.append(contentsOf: galleryItems)

        // 3. Videos from user-selected Files folder (if any)
        if let folderURL = selectedFolderURL {
            let folderItems = await buildFolderVideoItems(in: folderURL, defaultAuthor: "Локальные видео")
            combinedItems.append(contentsOf: folderItems)
        }

        if shuffleOnComplete {
            combinedItems.shuffle()
        }

        videos = combinedItems
        isScanning = false

        let itemsToEnrich = combinedItems
        metadataHydrationTask = Task { [weak self] in
            guard let self else { return }
            await self.hydrateMetadataInParallel(for: itemsToEnrich)
        }
    }

    private struct ScannedPhotoAssetInfo {
        let localIdentifier: String
        let originalFilename: String
        let duration: Double?
    }

    private func buildAllGalleryVideoItems() async -> [VideoItem] {
        photoAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        let autoEnabled = isAutoGalleryEnabled && isPhotoAccessAuthorized
        let manualRecords = importedGalleryRecords

        guard autoEnabled || !manualRecords.isEmpty else { return [] }

        let scannedAssets: [ScannedPhotoAssetInfo] = await Task.detached(priority: .userInitiated) {
            var collected: [ScannedPhotoAssetInfo] = []
            var seenIDs = Set<String>()

            if autoEnabled {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                let allVideos = PHAsset.fetchAssets(with: .video, options: options)
                collected.reserveCapacity(allVideos.count)

                allVideos.enumerateObjects { asset, _, _ in
                    let id = asset.localIdentifier
                    guard !seenIDs.contains(id) else { return }
                    seenIDs.insert(id)

                    let resources = PHAssetResource.assetResources(for: asset)
                    let filename = resources.first?.originalFilename
                        ?? resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo })?.originalFilename
                        ?? "video_\(id.prefix(8)).mp4"

                    collected.append(ScannedPhotoAssetInfo(
                        localIdentifier: id,
                        originalFilename: filename,
                        duration: asset.duration > 0 ? asset.duration : nil
                    ))
                }
            }

            if !manualRecords.isEmpty {
                let missingManualIDs = manualRecords.map(\.localIdentifier).filter { !seenIDs.contains($0) }
                if !missingManualIDs.isEmpty {
                    let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: missingManualIDs, options: nil)
                    var durationByID: [String: Double] = [:]
                    fetchResult.enumerateObjects { asset, _, _ in
                        if asset.duration > 0 {
                            durationByID[asset.localIdentifier] = asset.duration
                        }
                    }

                    for record in manualRecords where !seenIDs.contains(record.localIdentifier) {
                        seenIDs.insert(record.localIdentifier)
                        collected.append(ScannedPhotoAssetInfo(
                            localIdentifier: record.localIdentifier,
                            originalFilename: record.originalFilename,
                            duration: durationByID[record.localIdentifier]
                        ))
                    }
                }
            }

            return collected
        }.value

        var items: [VideoItem] = []
        items.reserveCapacity(scannedAssets.count)

        for info in scannedAssets {
            let cachedMappedID = await MetadataCacheManager.shared.cachedVideoID(forLookupKey: info.originalFilename)
            let isIgnored = await MetadataCacheManager.shared.isIgnoredLookup(forFileName: info.originalFilename)
            var resolvedYouTubeID = isIgnored
                ? nil
                : (cachedMappedID ?? YouTubeIDParser.extractVideoID(from: info.originalFilename))

            var title: String?
            var authorName: String?
            var authorURL: String?
            var descriptionText: String?
            var comments: [VideoComment] = []
            var thumbnailLocalPath: String?

            if !isIgnored, let cached = await MetadataCacheManager.shared.cachedMetadata(
                forFileName: info.originalFilename,
                explicitYouTubeID: resolvedYouTubeID
            ) {
                resolvedYouTubeID = cached.youtubeID
                title = cached.title
                authorName = cached.authorName
                authorURL = cached.authorURL
                descriptionText = cached.descriptionText
                comments = cached.comments ?? []
                thumbnailLocalPath = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName)
            }

            if thumbnailLocalPath == nil {
                thumbnailLocalPath = await MetadataCacheManager.shared.localGeneratedThumbnailPath(forVideoKey: info.localIdentifier)
            }

            let needsUserMatch = await MetadataCacheManager.shared.isUncertainLookup(forFileName: info.originalFilename)
            let resolvedTitle = (title?.isEmpty == false ? title! : YouTubeIDParser.fallbackTitle(from: info.originalFilename))
            let resolvedAuthor = (authorName?.isEmpty == false ? authorName! : "Галерея iPhone")

            items.append(VideoItem(
                id: "photo:\(info.localIdentifier)",
                source: .photoLibrary(localIdentifier: info.localIdentifier),
                fileName: info.originalFilename,
                youtubeID: resolvedYouTubeID,
                title: resolvedTitle,
                authorName: resolvedAuthor,
                authorURL: authorURL,
                descriptionText: descriptionText,
                comments: comments,
                thumbnailLocalPath: thumbnailLocalPath,
                durationSeconds: info.duration,
                needsUserMatch: needsUserMatch
            ))
        }

        return items
    }

    private func buildFolderVideoItems(in folderURL: URL, defaultAuthor: String) async -> [VideoItem] {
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
                while let fileURL = enumerator.nextObject() as? URL {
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
            let stem = YouTubeIDParser.stripVideoExtension(from: fileName)
            let parsedYouTubeID = YouTubeIDParser.extractVideoID(from: fileName)

            let jsonEntry = scannedResult.jsonMap[fileName.lowercased()]
                ?? scannedResult.jsonMap[stem.lowercased()]
                ?? (parsedYouTubeID.flatMap { scannedResult.jsonMap[$0.lowercased()] })

            let isIgnored = await MetadataCacheManager.shared.isIgnoredLookup(forFileName: fileName)
            let cachedMappedID = await MetadataCacheManager.shared.cachedVideoID(forLookupKey: fileName)
            var effectiveYouTubeID = isIgnored
                ? nil
                : (jsonEntry?.resolvedVideoID ?? cachedMappedID ?? parsedYouTubeID)

            var title = jsonEntry?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty ?? true { title = nil }
            var authorName = jsonEntry?.resolvedAuthor
            var authorURL = jsonEntry?.resolvedAuthorURL
            var descriptionText = jsonEntry?.descriptionText
            var comments: [VideoComment] = []
            var thumbnailLocalPath: String?

            if let jsonThumb = jsonEntry?.thumbnail, !jsonThumb.isEmpty {
                let candidateURL = folderURL.appendingPathComponent(jsonThumb)
                if FileManager.default.fileExists(atPath: candidateURL.path) {
                    thumbnailLocalPath = candidateURL.path
                }
            }

            if !isIgnored, let cached = await MetadataCacheManager.shared.cachedMetadata(
                forFileName: fileName,
                explicitYouTubeID: effectiveYouTubeID
            ) {
                effectiveYouTubeID = cached.youtubeID
                if title == nil || title == effectiveYouTubeID { title = cached.title }
                if authorName == nil { authorName = cached.authorName }
                if authorURL == nil { authorURL = cached.authorURL }
                if descriptionText == nil { descriptionText = cached.descriptionText }
                comments = cached.comments ?? []
                if thumbnailLocalPath == nil,
                   let cachedThumb = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName) {
                    thumbnailLocalPath = cachedThumb
                }
            }

            if thumbnailLocalPath == nil {
                thumbnailLocalPath = await MetadataCacheManager.shared.localGeneratedThumbnailPath(forVideoKey: fileName)
            }

            let needsUserMatch = await MetadataCacheManager.shared.isUncertainLookup(forFileName: fileName)
            let resolvedTitle = title ?? YouTubeIDParser.fallbackTitle(from: fileName)
            let resolvedAuthor = authorName ?? defaultAuthor

            initialItems.append(VideoItem(
                id: fileURL.path,
                source: .localFile(fileURL),
                fileName: fileName,
                youtubeID: effectiveYouTubeID,
                title: resolvedTitle,
                authorName: resolvedAuthor,
                authorURL: authorURL,
                descriptionText: descriptionText,
                comments: comments,
                thumbnailLocalPath: thumbnailLocalPath,
                durationSeconds: nil,
                needsUserMatch: needsUserMatch
            ))
        }

        return initialItems
    }

    // MARK: - 5x Faster Parallel Metadata Hydration with Live Progress

    private struct HydratedUpdate: Sendable {
        let itemID: String
        let youtubeID: String?
        let title: String
        let authorName: String
        let authorURL: String?
        let descriptionText: String?
        let comments: [VideoComment]
        let thumbnailLocalPath: String?
        let durationSeconds: Double?
        let needsUserMatch: Bool
    }

    private func hydrateMetadataInParallel(for items: [VideoItem]) async {
        guard !items.isEmpty else {
            isHydratingMetadata = false
            hydrationCompleted = 0
            hydrationTotal = 0
            return
        }

        isHydratingMetadata = true
        hydrationCompleted = 0
        hydrationTotal = items.count

        defer {
            isHydratingMetadata = false
        }

        let maxConcurrency = 5
        var nextIndex = 0

        await withTaskGroup(of: HydratedUpdate?.self) { group in
            let initialBatch = min(maxConcurrency, items.count)
            for _ in 0..<initialBatch {
                let item = items[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.hydrateSingleItem(item)
                }
            }

            for await update in group {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }

                hydrationCompleted += 1
                if let update {
                    applyHydratedUpdate(update)
                }

                if nextIndex < items.count {
                    let nextItem = items[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.hydrateSingleItem(nextItem)
                    }
                }
            }
        }
    }

    nonisolated private static func hydrateSingleItem(_ item: VideoItem) async -> HydratedUpdate? {
        if Task.isCancelled { return nil }

        var updatedYouTubeID = item.youtubeID
        var updatedTitle = item.title
        var updatedAuthor = item.authorName
        var updatedAuthorURL = item.authorURL
        var updatedDescription = item.descriptionText
        var updatedComments = item.comments
        var updatedThumbPath = item.thumbnailLocalPath
        var updatedDuration = item.durationSeconds
        var updatedNeedsUserMatch = item.needsUserMatch

        // 1. 3-step YouTube resolution (with optional Gemini / DeepSeek AI disambiguation)
        let resolution = await MetadataCacheManager.shared.resolveAndCacheMetadata(
            forFileName: item.fileName,
            explicitYouTubeID: item.youtubeID,
            durationSeconds: item.durationSeconds
        )

        updatedNeedsUserMatch = resolution.needsUserMatch
        if let cached = resolution.metadata {
            updatedYouTubeID = cached.youtubeID
            if !cached.title.isEmpty { updatedTitle = cached.title }
            if !cached.authorName.isEmpty { updatedAuthor = cached.authorName }
            if let url = cached.authorURL { updatedAuthorURL = url }
            if let desc = cached.descriptionText { updatedDescription = desc }
            if let fetchedComments = cached.comments { updatedComments = fetchedComments }
            if let thumbPath = await MetadataCacheManager.shared.thumbnailPath(forFileName: cached.thumbnailFileName) {
                updatedThumbPath = thumbPath
            }
        }

        // 2. Local fallback frame thumbnail & duration
        if updatedThumbPath == nil || updatedDuration == nil {
            switch item.source {
            case .localFile(let fileURL):
                let localInfo = await MetadataCacheManager.shared.generateLocalThumbnailIfNeeded(
                    for: fileURL,
                    key: item.fileName
                )
                if updatedThumbPath == nil { updatedThumbPath = localInfo.thumbnailPath }
                if updatedDuration == nil { updatedDuration = localInfo.duration }

            case .photoLibrary(let localIdentifier):
                let photoInfo = await MetadataCacheManager.shared.generatePhotoAssetThumbnailIfNeeded(
                    localIdentifier: localIdentifier,
                    key: localIdentifier
                )
                if updatedThumbPath == nil { updatedThumbPath = photoInfo.thumbnailPath }
                if updatedDuration == nil { updatedDuration = photoInfo.duration }
            }
        }

        return HydratedUpdate(
            itemID: item.id,
            youtubeID: updatedYouTubeID,
            title: updatedTitle,
            authorName: updatedAuthor,
            authorURL: updatedAuthorURL,
            descriptionText: updatedDescription,
            comments: updatedComments,
            thumbnailLocalPath: updatedThumbPath,
            durationSeconds: updatedDuration,
            needsUserMatch: updatedNeedsUserMatch
        )
    }

    private func applyHydratedUpdate(_ update: HydratedUpdate) {
        guard let index = videos.firstIndex(where: { $0.id == update.itemID }) else { return }
        var current = videos[index]
        let changed =
            current.youtubeID != update.youtubeID ||
            current.title != update.title ||
            current.authorName != update.authorName ||
            current.authorURL != update.authorURL ||
            current.descriptionText != update.descriptionText ||
            current.comments != update.comments ||
            current.thumbnailLocalPath != update.thumbnailLocalPath ||
            current.durationSeconds != update.durationSeconds ||
            current.needsUserMatch != update.needsUserMatch

        if changed {
            current.youtubeID = update.youtubeID
            current.title = update.title
            current.authorName = update.authorName
            current.authorURL = update.authorURL
            current.descriptionText = update.descriptionText
            current.comments = update.comments
            current.thumbnailLocalPath = update.thumbnailLocalPath
            current.durationSeconds = update.durationSeconds
            current.needsUserMatch = update.needsUserMatch
            videos[index] = current
        }
    }

    // MARK: - videos.json Loader

    nonisolated private static func loadVideosJSON(in folderURL: URL) -> [String: LocalVideosJSONEntry] {
        let jsonURL = folderURL.appendingPathComponent("videos.json")
        guard let data = try? Data(contentsOf: jsonURL) else {
            return [:]
        }

        var map: [String: LocalVideosJSONEntry] = [:]

        if let array = try? JSONDecoder().decode([LocalVideosJSONEntry].self, from: data) {
            for entry in array {
                if let fileKey = entry.resolvedFileKey {
                    map[fileKey.lowercased()] = entry
                    let stem = YouTubeIDParser.stripVideoExtension(from: fileKey)
                    if !stem.isEmpty { map[stem.lowercased()] = entry }
                }
                if let idKey = entry.resolvedVideoID {
                    map[idKey.lowercased()] = entry
                }
            }
            return map
        }

        if let dict = try? JSONDecoder().decode([String: LocalVideosJSONEntry].self, from: data) {
            for (key, entry) in dict {
                map[key.lowercased()] = entry
                let stem = YouTubeIDParser.stripVideoExtension(from: key)
                if !stem.isEmpty { map[stem.lowercased()] = entry }
            }
            return map
        }

        return map
    }
}

// MARK: - UIDocumentPickerViewController Wrapper (Folder Picker)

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

// MARK: - PHPickerViewController Wrapper (Optional Manual Video Import from Gallery)

struct PhotoLibraryPickerView: UIViewControllerRepresentable {
    let onPicked: ([PHPickerResult]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .videos
        config.selectionLimit = 0
        config.preferredAssetRepresentationMode = .current

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([PHPickerResult]) -> Void

        init(onPicked: @escaping ([PHPickerResult]) -> Void) {
            self.onPicked = onPicked
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            onPicked(results)
        }
    }
}
