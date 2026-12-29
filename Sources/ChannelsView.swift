import SwiftUI

struct ChannelsView: View {
    @EnvironmentObject private var folderManager: FolderManager

    @State private var searchText: String = ""
    @State private var navigationPath = NavigationPath()

    private var filteredChannels: [ChannelSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return folderManager.channels }
        return folderManager.channels.filter {
            $0.authorName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                OfflineTubeTheme.background
                    .ignoresSafeArea()

                if !folderManager.hasAnyContentSource {
                    VStack(spacing: 14) {
                        Image(systemName: "person.2.slash")
                            .font(.system(size: 46))
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                        Text("Галерея ещё не подключена")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Разрешите доступ к Галерее iPhone, чтобы все видео и каналы загрузились автоматически.")
                            .font(.subheadline)
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)

                        Button {
                            Task {
                                await folderManager.requestGalleryAccessAndLoadAll()
                            }
                        } label: {
                            Text("Загрузить все видео из Галереи")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(OfflineTubeTheme.accentRed)
                                .clipShape(Capsule())
                        }
                        .padding(.top, 4)
                    }
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(OfflineTubeTheme.secondaryText)

                            TextField("Поиск по каналам", text: $searchText)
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

                        ScrollView {
                            LazyVStack(spacing: 10) {
                                if filteredChannels.isEmpty {
                                    VStack(spacing: 10) {
                                        Image(systemName: "person.crop.circle.badge.questionmark")
                                            .font(.system(size: 42))
                                            .foregroundColor(OfflineTubeTheme.secondaryText)
                                        Text(searchText.isEmpty ? "Каналы не найдены" : "Автор не найден")
                                            .font(.headline)
                                            .foregroundColor(.white)
                                    }
                                    .padding(.top, 60)
                                } else {
                                    ForEach(filteredChannels) { channel in
                                        Button {
                                            navigationPath.append(AuthorRoute(authorName: channel.authorName))
                                        } label: {
                                            HStack(spacing: 14) {
                                                AuthorAvatarView(authorName: channel.authorName, size: 50)

                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text(channel.authorName)
                                                        .font(.body.weight(.semibold))
                                                        .foregroundColor(.white)
                                                        .lineLimit(1)

                                                    Text(FormattingHelper.videoCountLabel(channel.videoCount))
                                                        .font(.subheadline)
                                                        .foregroundColor(OfflineTubeTheme.secondaryText)
                                                }

                                                Spacer()

                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundColor(OfflineTubeTheme.secondaryText)
                                            }
                                            .padding(12)
                                            .background(OfflineTubeTheme.surface)
                                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .refreshable {
                            await folderManager.refresh()
                        }
                    }
                }
            }
            .navigationTitle("Каналы")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: AuthorRoute.self) { route in
                AuthorDetailView(authorName: route.authorName) { video in
                    navigationPath.append(video)
                }
            }
            .navigationDestination(for: VideoItem.self) { video in
                WatchView(initialVideo: video) { authorName in
                    navigationPath.append(AuthorRoute(authorName: authorName))
                }
            }
        }
    }
}
