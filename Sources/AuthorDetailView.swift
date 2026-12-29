import SwiftUI

struct AuthorDetailView: View {
    @EnvironmentObject private var folderManager: FolderManager

    let authorName: String
    let onSelectVideo: (VideoItem) -> Void

    @State private var searchText: String = ""

    private var allAuthorVideos: [VideoItem] {
        folderManager.videos(for: authorName)
    }

    private var filteredAuthorVideos: [VideoItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allAuthorVideos }
        return allAuthorVideos.filter {
            $0.title.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        ZStack {
            OfflineTubeTheme.background
                .ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 18) {
                    // Channel Header
                    VStack(spacing: 14) {
                        AuthorAvatarView(authorName: authorName, size: 80)
                            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)

                        VStack(spacing: 6) {
                            Text(authorName)
                                .font(.title2.weight(.bold))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)

                            Text(FormattingHelper.videoCountLabel(allAuthorVideos.count))
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .padding(.horizontal, 16)
                    .background(OfflineTubeTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    // In-channel search bar
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(OfflineTubeTheme.secondaryText)

                        TextField("Поиск на канале", text: $searchText)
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

                    if filteredAuthorVideos.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 34))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                            Text("Видео на этом канале не найдены")
                                .font(.subheadline)
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                        }
                        .padding(.top, 40)
                    } else {
                        ForEach(filteredAuthorVideos) { video in
                            VideoCardView(
                                video: video,
                                onSelectVideo: {
                                    onSelectVideo(video)
                                },
                                onSelectAuthor: {}
                            )
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .navigationTitle(authorName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
