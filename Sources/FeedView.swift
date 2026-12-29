import SwiftUI
import UIKit

struct FeedView: View {
    @EnvironmentObject private var folderManager: FolderManager

    @State private var searchText: String = ""
    @State private var showingFolderPicker: Bool = false
    @State private var showingPhotoPicker: Bool = false
    @State private var navigationPath = NavigationPath()

    private var filteredVideos: [VideoItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return folderManager.videos }
        return folderManager.videos.filter { video in
            video.title.localizedCaseInsensitiveContains(query) ||
            video.authorName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                OfflineTubeTheme.background
                    .ignoresSafeArea()

                if !folderManager.hasAnyContentSource {
                    emptySourcesState
                } else {
                    feedContent
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(OfflineTubeTheme.accentRed)
                        Text("OfflineTube")
                            .font(.title3.weight(.bold))
                            .foregroundColor(.white)
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if folderManager.hasAnyContentSource {
                        Button {
                            folderManager.shuffleFeed()
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .accessibilityLabel("Перемешать ленту")
                    }

                    Button {
                        showingPhotoPicker = true
                    } label: {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .accessibilityLabel("Импортировать видео из Галереи")

                    Button {
                        showingFolderPicker = true
                    } label: {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .accessibilityLabel("Выбрать папку с видео")
                }
            }
            .navigationDestination(for: VideoItem.self) { video in
                WatchView(initialVideo: video) { authorName in
                    navigationPath.append(AuthorRoute(authorName: authorName))
                }
            }
            .navigationDestination(for: AuthorRoute.self) { route in
                AuthorDetailView(authorName: route.authorName) { video in
                    navigationPath.append(video)
                }
            }
            .sheet(isPresented: $showingFolderPicker) {
                FolderPickerView { url in
                    showingFolderPicker = false
                    folderManager.selectFolder(url)
                }
            }
            .sheet(isPresented: $showingPhotoPicker) {
                PhotoLibraryPickerView { results in
                    showingPhotoPicker = false
                    folderManager.importFromPhotoLibrary(results: results)
                }
            }
        }
    }

    private var emptySourcesState: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.system(size: 64))
                .foregroundColor(OfflineTubeTheme.accentRed)

            VStack(spacing: 8) {
                Text("Добро пожаловать в OfflineTube")
                    .font(.title2.weight(.bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Text("Импортируйте видео прямо из Галереи iPhone или выберите локальную папку. Обложки, описания и комментарии подгрузятся по ID и сохранятся для 100% офлайн-просмотра.")
                    .font(.subheadline)
                    .foregroundColor(OfflineTubeTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            VStack(spacing: 12) {
                Button {
                    showingPhotoPicker = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                        Text("Импортировать видео из Галереи")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: 300)
                    .padding(.vertical, 14)
                    .background(OfflineTubeTheme.accentRed)
                    .clipShape(Capsule())
                }

                Button {
                    showingFolderPicker = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                        Text("Выбрать папку с видео")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: 300)
                    .padding(.vertical, 14)
                    .background(OfflineTubeTheme.surface)
                    .clipShape(Capsule())
                }
            }
            .padding(.top, 6)
        }
        .padding()
    }

    private var feedContent: some View {
        VStack(spacing: 0) {
            // Search bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(OfflineTubeTheme.secondaryText)

                TextField("Поиск по видео и авторам", text: $searchText)
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(OfflineTubeTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let status = folderManager.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(spacing: 20) {
                    if folderManager.isScanning && folderManager.videos.isEmpty {
                        ProgressView("Загрузка видео...")
                            .tint(.white)
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                            .padding(.top, 60)
                    } else if filteredVideos.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: searchText.isEmpty ? "film.stack" : "magnifyingglass")
                                .font(.system(size: 40))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                            Text(searchText.isEmpty ? "Видео не найдены" : "Ничего не найдено")
                                .font(.headline)
                                .foregroundColor(.white)
                            if searchText.isEmpty {
                                Text("Импортируйте ролики из Галереи или выберите папку с .mp4, .mov, .m4v")
                                    .font(.subheadline)
                                    .foregroundColor(OfflineTubeTheme.secondaryText)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 24)
                            }
                        }
                        .padding(.top, 64)
                    } else {
                        ForEach(filteredVideos) { video in
                            VideoCardView(
                                video: video,
                                onSelectVideo: {
                                    navigationPath.append(video)
                                },
                                onSelectAuthor: {
                                    navigationPath.append(AuthorRoute(authorName: video.authorName))
                                }
                            )
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .refreshable {
                await folderManager.refresh()
            }
        }
    }
}

// MARK: - Navigation Route for Author

struct AuthorRoute: Hashable {
    let authorName: String
}

// MARK: - Reusable YouTube-Style Video Card

struct VideoCardView: View {
    let video: VideoItem
    let onSelectVideo: () -> Void
    let onSelectAuthor: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onSelectVideo) {
                VideoThumbnailView(
                    thumbnailPath: video.thumbnailLocalPath,
                    durationSeconds: video.durationSeconds,
                    cornerRadius: 12
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 12) {
                Button(action: onSelectAuthor) {
                    AuthorAvatarView(authorName: video.authorName, size: 38)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    Button(action: onSelectVideo) {
                        Text(video.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    Button(action: onSelectAuthor) {
                        Text(video.authorName)
                            .font(.caption.weight(.medium))
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12)
    }
}

// MARK: - Cached Local 16:9 Thumbnail View

struct VideoThumbnailView: View {
    let thumbnailPath: String?
    let durationSeconds: Double?
    var cornerRadius: CGFloat = 12

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay(
                    Group {
                        if let path = thumbnailPath, let uiImage = UIImage(contentsOfFile: path) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                OfflineTubeTheme.surface
                                Image(systemName: "play.rectangle.fill")
                                    .font(.system(size: 36))
                                    .foregroundColor(Color.white.opacity(0.28))
                            }
                        }
                    }
                )
                .clipped()

            if let durationLabel = FormattingHelper.formatDuration(durationSeconds) {
                Text(durationLabel)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.82))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
