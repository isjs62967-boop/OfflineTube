import SwiftUI

struct WatchView: View {
    @EnvironmentObject private var folderManager: FolderManager

    let initialVideo: VideoItem
    let onSelectAuthor: (String) -> Void

    @StateObject private var playerController = CustomPlayerController()
    @State private var currentVideo: VideoItem
    @State private var recommendations: [VideoItem] = []
    @State private var isFullscreen: Bool = false

    init(initialVideo: VideoItem, onSelectAuthor: @escaping (String) -> Void) {
        self.initialVideo = initialVideo
        self.onSelectAuthor = onSelectAuthor
        _currentVideo = State(initialValue: initialVideo)
    }

    private var authorVideoCount: Int {
        folderManager.videos(for: currentVideo.authorName).count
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
                        title: currentVideo.title,
                        isFullscreen: $isFullscreen
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Video Title
                        Text(currentVideo.title)
                            .font(.headline.weight(.bold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 14)
                            .padding(.top, 14)

                        // Author Pill (opens AuthorDetailView)
                        Button {
                            playerController.pause()
                            onSelectAuthor(currentVideo.authorName)
                        } label: {
                            HStack(spacing: 12) {
                                AuthorAvatarView(authorName: currentVideo.authorName, size: 42)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(currentVideo.authorName)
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

                        // Recommendations Section (15 shuffled videos)
                        if !recommendations.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Рекомендации")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 4)

                                LazyVStack(spacing: 18) {
                                    ForEach(recommendations) { recommended in
                                        VideoCardView(
                                            video: recommended,
                                            onSelectVideo: {
                                                switchToVideo(recommended)
                                            },
                                            onSelectAuthor: {
                                                playerController.pause()
                                                onSelectAuthor(recommended.authorName)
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
        .fullScreenCover(isPresented: $isFullscreen, onDismiss: {
            OrientationManager.setOrientation(.portrait, rotateTo: .portrait)
        }) {
            CustomPlayerView(
                controller: playerController,
                title: currentVideo.title,
                isFullscreen: $isFullscreen
            )
            .background(Color.black.ignoresSafeArea())
            .statusBarHidden(true)
        }
        .onAppear {
            playerController.load(url: currentVideo.fileURL, autoplay: true)
            if recommendations.isEmpty {
                recommendations = folderManager.randomRecommendations(excluding: currentVideo.id, limit: 15)
            }
        }
        .onDisappear {
            if !isFullscreen {
                playerController.pause()
                OrientationManager.setOrientation(.portrait, rotateTo: .portrait)
            }
        }
    }

    private func switchToVideo(_ video: VideoItem) {
        currentVideo = video
        playerController.load(url: video.fileURL, autoplay: true)
        recommendations = folderManager.randomRecommendations(excluding: video.id, limit: 15)
    }
}
