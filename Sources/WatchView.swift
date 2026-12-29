import SwiftUI

struct WatchView: View {
    @EnvironmentObject private var folderManager: FolderManager
    @EnvironmentObject private var settings: PlayerSettingsManager

    let initialVideo: VideoItem
    let onSelectAuthor: (String) -> Void

    @StateObject private var playerController = CustomPlayerController()
    @State private var currentVideo: VideoItem
    @State private var recommendations: [VideoItem] = []
    @State private var isFullscreen: Bool = false
    @State private var isDescriptionExpanded: Bool = false
    @State private var showingCommentsSheet: Bool = false
    @State private var showingPlayerSettingsSheet: Bool = false
    @State private var showingMatchPickerSheet: Bool = false

    init(initialVideo: VideoItem, onSelectAuthor: @escaping (String) -> Void) {
        self.initialVideo = initialVideo
        self.onSelectAuthor = onSelectAuthor
        _currentVideo = State(initialValue: initialVideo)
    }

    private var liveVideo: VideoItem {
        folderManager.video(withID: currentVideo.id) ?? currentVideo
    }

    private var authorVideoCount: Int {
        folderManager.videos(for: liveVideo.authorName).count
    }

    private var trimmedDescription: String {
        (liveVideo.descriptionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var playbackModeStatusLabel: String {
        if settings.loopVideo {
            return "Повтор вкл."
        }
        return settings.autoplayNext ? "Автопереключение вкл." : "Автопереключение выкл."
    }

    var body: some View {
        ZStack {
            OfflineTubeTheme.background
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Inline 16:9 Custom Player (strictly no AVPlayerViewController, no 2x speed)
                if !isFullscreen {
                    CustomPlayerView(
                        controller: playerController,
                        title: liveVideo.title,
                        isFullscreen: $isFullscreen
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 1. Video Title & Source Meta
                        VStack(alignment: .leading, spacing: 6) {
                            Text(liveVideo.title)
                                .font(.headline.weight(.bold))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.leading)

                            HStack(spacing: 8) {
                                Label(
                                    liveVideo.isDownloadedInApp
                                        ? "Скачано в OfflineTube"
                                        : (liveVideo.isFromPhotoLibrary ? "Галерея iPhone" : "Локальный файл"),
                                    systemImage: liveVideo.isDownloadedInApp
                                        ? "arrow.down.circle.fill"
                                        : (liveVideo.isFromPhotoLibrary ? "photo.on.rectangle" : "folder")
                                )
                                if let ytID = liveVideo.youtubeID {
                                    Text("•")
                                    Text("ID: \(ytID)")
                                }
                                if let duration = FormattingHelper.formatDuration(liveVideo.durationSeconds) {
                                    Text("•")
                                    Text(duration)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    showingMatchPickerSheet = true
                                } label: {
                                    Label(liveVideo.needsUserMatch ? "Уточнить" : "Обложка", systemImage: "wand.and.stars")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(liveVideo.needsUserMatch ? .black : .white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(liveVideo.needsUserMatch ? Color.yellow : OfflineTubeTheme.surface)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.caption)
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                            .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 14)

                        // 2. Channel / Author Bar (opens AuthorDetailView)
                        Button {
                            playerController.pause()
                            onSelectAuthor(liveVideo.authorName)
                        } label: {
                            HStack(spacing: 12) {
                                AuthorAvatarView(authorName: liveVideo.authorName, size: 42)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(liveVideo.authorName)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)

                                    Text(FormattingHelper.videoCountLabel(authorVideoCount))
                                        .font(.caption)
                                        .foregroundColor(OfflineTubeTheme.secondaryText)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(OfflineTubeTheme.secondaryText)
                            }
                            .padding(12)
                            .background(OfflineTubeTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 14)

                        // 3. Expandable Description Card (100% offline cached)
                        descriptionCard
                            .padding(.horizontal, 14)

                        // 4. Comments Block (100% offline cached)
                        commentsCard
                            .padding(.horizontal, 14)

                        // 5. 15 Shuffled Recommendations (same author prioritized + remaining Gallery videos)
                        if !recommendations.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("Рекомендации")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.white)

                                    Spacer()

                                    Button {
                                        showingPlayerSettingsSheet = true
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(playbackModeStatusLabel)
                                            Image(systemName: "gearshape")
                                        }
                                        .font(.caption2.weight(.medium))
                                        .foregroundColor(OfflineTubeTheme.secondaryText)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.top, 6)

                                LazyVStack(spacing: 18) {
                                    ForEach(recommendations) { recommended in
                                        let freshRecommended = folderManager.video(withID: recommended.id) ?? recommended
                                        VideoCardView(
                                            video: freshRecommended,
                                            onSelectVideo: {
                                                switchToVideo(freshRecommended)
                                            },
                                            onSelectAuthor: {
                                                playerController.pause()
                                                onSelectAuthor(freshRecommended.authorName)
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 28)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingPlayerSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundColor(.white)
                }
                .accessibilityLabel("Настройки плеера")
            }
        }
        .fullScreenCover(isPresented: $isFullscreen, onDismiss: {
            OrientationManager.setOrientation(.portrait, rotateTo: .portrait)
        }) {
            CustomPlayerView(
                controller: playerController,
                title: liveVideo.title,
                isFullscreen: $isFullscreen
            )
            .background(Color.black.ignoresSafeArea())
            .statusBarHidden(true)
        }
        .sheet(isPresented: $showingCommentsSheet) {
            CommentsSheetView(comments: liveVideo.comments)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingPlayerSettingsSheet) {
            PlayerSettingsSheetView(showLibrarySection: false)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingMatchPickerSheet) {
            VideoMatchPickerView(video: liveVideo)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            playerController.load(source: liveVideo.source, autoplay: true)
            if recommendations.isEmpty {
                let nextRecs = folderManager.randomRecommendations(for: liveVideo, limit: 15)
                recommendations = nextRecs
                bindEndPlaybackHandler(nextVideo: nextRecs.first)
            } else {
                bindEndPlaybackHandler(nextVideo: recommendations.first)
            }
        }
        .onChange(of: settings.autoplayNext) { _ in
            bindEndPlaybackHandler(nextVideo: recommendations.first)
        }
        .onChange(of: settings.loopVideo) { _ in
            bindEndPlaybackHandler(nextVideo: recommendations.first)
        }
        .onDisappear {
            if !isFullscreen {
                playerController.pause()
                OrientationManager.setOrientation(.portrait, rotateTo: .portrait)
            }
        }
    }

    // MARK: - Description Card

    private var descriptionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Описание")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                Spacer()
                Text(isDescriptionExpanded ? "Свернуть" : "Ещё")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(OfflineTubeTheme.secondaryText)
            }

            if !trimmedDescription.isEmpty {
                Text(trimmedDescription)
                    .font(.footnote)
                    .foregroundColor(Color(white: 0.88))
                    .lineLimit(isDescriptionExpanded ? nil : 2)
                    .multilineTextAlignment(.leading)
            } else {
                Text("Описание не найдено или ещё не загружено")
                    .font(.footnote)
                    .foregroundColor(OfflineTubeTheme.secondaryText)
            }

            if isDescriptionExpanded, let watchURL = liveVideo.youtubeWatchURL {
                Divider()
                    .background(Color.white.opacity(0.12))
                Text(watchURL)
                    .font(.caption2.monospaced())
                    .foregroundColor(Color(red: 0.42, green: 0.72, blue: 1.0))
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OfflineTubeTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                isDescriptionExpanded.toggle()
            }
        }
    }

    // MARK: - Comments Card

    private var commentsCard: some View {
        Button {
            if !liveVideo.comments.isEmpty {
                showingCommentsSheet = true
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Комментарии")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)

                    if !liveVideo.comments.isEmpty {
                        Text("\(liveVideo.comments.count)")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                    }

                    Spacer()

                    if !liveVideo.comments.isEmpty {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                    }
                }

                if let firstComment = liveVideo.comments.first {
                    HStack(alignment: .top, spacing: 10) {
                        AuthorAvatarView(authorName: firstComment.author, size: 28)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(firstComment.author)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                                .lineLimit(1)

                            Text(firstComment.text)
                                .font(.caption)
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                } else {
                    Text("Комментарии отключены или ещё не загружены")
                        .font(.caption)
                        .foregroundColor(OfflineTubeTheme.secondaryText)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OfflineTubeTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Video Switching, Loop & Auto-Advance

    private func switchToVideo(_ video: VideoItem) {
        let resolved = folderManager.video(withID: video.id) ?? video
        currentVideo = resolved
        isDescriptionExpanded = false
        let nextRecs = folderManager.randomRecommendations(for: resolved, limit: 15)
        recommendations = nextRecs
        bindEndPlaybackHandler(nextVideo: nextRecs.first)
        playerController.load(source: resolved.source, autoplay: true)
    }

    private func bindEndPlaybackHandler(nextVideo: VideoItem?) {
        playerController.onPlaybackEnded = {
            if settings.loopVideo {
                playerController.seek(to: 0)
                playerController.play()
                return
            }
            if settings.autoplayNext, let nextVideo {
                switchToVideo(nextVideo)
            }
        }
    }
}

// MARK: - Full Comments Sheet (100% Offline)

private struct CommentsSheetView: View {
    let comments: [VideoComment]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                OfflineTubeTheme.background
                    .ignoresSafeArea()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(comments) { comment in
                            HStack(alignment: .top, spacing: 12) {
                                AuthorAvatarView(authorName: comment.author, size: 34)

                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(comment.author)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(OfflineTubeTheme.secondaryText)
                                            .lineLimit(1)

                                        if let published = comment.publishedTime, !published.isEmpty {
                                            Text("• \(published)")
                                                .font(.caption2)
                                                .foregroundColor(OfflineTubeTheme.secondaryText.opacity(0.8))
                                                .lineLimit(1)
                                        }
                                    }

                                    Text(comment.text)
                                        .font(.subheadline)
                                        .foregroundColor(.white)
                                        .multilineTextAlignment(.leading)

                                    if let likes = comment.likeCount, !likes.isEmpty {
                                        HStack(spacing: 4) {
                                            Image(systemName: "hand.thumbsup")
                                                .font(.caption2)
                                            Text(likes)
                                                .font(.caption2.weight(.medium))
                                        }
                                        .foregroundColor(OfflineTubeTheme.secondaryText)
                                        .padding(.top, 2)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)

                            Divider()
                                .background(Color.white.opacity(0.08))
                                .padding(.leading, 62)
                        }
                    }
                    .padding(.vertical, 14)
                }
            }
            .navigationTitle("Комментарии (\(comments.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
