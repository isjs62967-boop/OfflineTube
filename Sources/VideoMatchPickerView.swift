import SwiftUI
import UIKit

struct VideoMatchPickerView: View {
    @EnvironmentObject private var folderManager: FolderManager
    @EnvironmentObject private var settings: PlayerSettingsManager
    @Environment(\.dismiss) private var dismiss

    let video: VideoItem

    @State private var queryText: String
    @State private var candidates: [YouTubeSearchCandidate] = []
    @State private var isSearching: Bool = false
    @State private var isApplying: Bool = false
    @State private var isAskingAI: Bool = false
    @State private var aiRecommendedIndex: Int?
    @State private var aiReasonText: String?
    @State private var statusMessage: String?

    init(video: VideoItem) {
        self.video = video
        _queryText = State(initialValue: YouTubeIDParser.cleanSearchTitle(from: video.fileName))
    }

    private var pastedDirectVideoID: String? {
        YouTubeIDParser.extractVideoIDFromUserInput(queryText)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                OfflineTubeTheme.background
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // File context header
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Файл: \(video.fileName)")
                            .font(.caption)
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                            .lineLimit(1)

                        HStack(spacing: 8) {
                            TextField("Название ролика или ссылка YouTube", text: $queryText)
                                .foregroundColor(.white)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .onSubmit {
                                    Task { await runSearch(useAI: false) }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(OfflineTubeTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Button {
                                if let pasted = UIPasteboard.general.string {
                                    queryText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            } label: {
                                Image(systemName: "doc.on.clipboard")
                                    .foregroundColor(.white)
                                    .padding(10)
                                    .background(OfflineTubeTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .accessibilityLabel("Вставить из буфера")
                        }

                        HStack(spacing: 8) {
                            Button {
                                Task { await runSearch(useAI: false) }
                            } label: {
                                Label("Найти варианты", systemImage: "magnifyingglass")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(OfflineTubeTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(isSearching || isApplying)

                            Button {
                                Task { await runSearch(useAI: true) }
                            } label: {
                                HStack(spacing: 6) {
                                    if isAskingAI {
                                        ProgressView()
                                            .scaleEffect(0.75)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "sparkles")
                                    }
                                    Text(settings.isActiveAIConfigured
                                         ? "Подобрать (\(settings.selectedAIProvider.shortBadge))"
                                         : "ИИ не настроен")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(settings.isActiveAIConfigured
                                            ? OfflineTubeTheme.accentRed
                                            : Color.gray.opacity(0.35))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(!settings.isActiveAIConfigured || isSearching || isAskingAI || isApplying)
                        }

                        if let directID = pastedDirectVideoID {
                            Button {
                                Task { await applyMatch(youtubeID: directID) }
                            } label: {
                                Label("Привязать по вставленной ссылке (ID: \(directID))", systemImage: "link.badge.plus")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.green.opacity(0.75))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(isApplying)
                        }

                        if let aiReasonText, !aiReasonText.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "sparkles")
                                    .foregroundColor(.yellow)
                                    .font(.caption)
                                Text(aiReasonText)
                                    .font(.caption)
                                    .foregroundColor(Color(white: 0.9))
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.yellow.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        if let statusMessage, !statusMessage.isEmpty {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                    .padding(14)

                    Divider()
                        .background(Color.white.opacity(0.1))

                    if isSearching || isApplying {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(.white)
                            Text(isApplying ? "Загрузка обложки, описания и комментариев..." : "Поиск вариантов на YouTube...")
                                .font(.subheadline)
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if candidates.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "play.square.stack")
                                .font(.system(size: 38))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                            Text("Варианты не найдены")
                                .font(.headline)
                                .foregroundColor(.white)
                            Text("Попробуйте изменить запрос или вставить прямую ссылку YouTube выше.")
                                .font(.caption)
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 10) {
                                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                                    Button {
                                        Task { await applyMatch(youtubeID: candidate.videoID) }
                                    } label: {
                                        HStack(alignment: .top, spacing: 10) {
                                            AsyncImage(url: candidate.thumbnailURL) { phase in
                                                switch phase {
                                                case .success(let image):
                                                    image
                                                        .resizable()
                                                        .scaledToFill()
                                                default:
                                                    OfflineTubeTheme.surface
                                                }
                                            }
                                            .frame(width: 120, height: 68)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                            VStack(alignment: .leading, spacing: 4) {
                                                if aiRecommendedIndex == index {
                                                    Label("Рекомендует \(settings.selectedAIProvider.shortBadge)", systemImage: "sparkles")
                                                        .font(.caption2.weight(.bold))
                                                        .foregroundColor(.yellow)
                                                }

                                                Text(candidate.title)
                                                    .font(.footnote.weight(.bold))
                                                    .foregroundColor(.white)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)

                                                HStack(spacing: 6) {
                                                    Text(candidate.authorName)
                                                        .lineLimit(1)
                                                    if let dur = candidate.durationText {
                                                        Text("• \(dur)")
                                                    }
                                                }
                                                .font(.caption2)
                                                .foregroundColor(OfflineTubeTheme.secondaryText)
                                            }

                                            Spacer(minLength: 0)
                                        }
                                        .padding(10)
                                        .background(aiRecommendedIndex == index
                                                    ? Color.yellow.opacity(0.14)
                                                    : OfflineTubeTheme.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(aiRecommendedIndex == index ? Color.yellow.opacity(0.6) : Color.clear, lineWidth: 1)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(12)
                        }
                    }

                    // Bottom bar: Keep local video without YouTube metadata
                    VStack(spacing: 0) {
                        Divider()
                            .background(Color.white.opacity(0.1))
                        Button {
                            Task {
                                isApplying = true
                                await folderManager.markVideoAsLocalOnly(video)
                                isApplying = false
                                dismiss()
                            }
                        } label: {
                            Label("Оставить локальное превью (не ролик YouTube)", systemImage: "film")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(OfflineTubeTheme.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .disabled(isApplying)
                    }
                    .background(OfflineTubeTheme.background)
                }
            }
            .navigationTitle("Уточнить ролик и обложку")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Закрыть") {
                        dismiss()
                    }
                    .foregroundColor(.white)
                }
            }
            .task {
                await runSearch(useAI: settings.isActiveAIConfigured)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func runSearch(useAI: Bool) async {
        statusMessage = nil
        aiRecommendedIndex = nil
        aiReasonText = nil

        var activeQuery = queryText.trimmingCharacters(in: .whitespacesAndNewlines)

        if useAI && settings.isActiveAIConfigured {
            isAskingAI = true
            let cfg = PlayerSettingsManager.readAIConfigSnapshot()
            if let refined = await AIService.shared.refineSearchQuery(fileName: activeQuery, config: cfg), !refined.isEmpty {
                activeQuery = refined
                queryText = refined
            }
        }

        isSearching = true
        let found = await MetadataCacheManager.shared.searchYouTubeCandidates(query: activeQuery, limit: 8)
        candidates = found
        isSearching = false

        if useAI && settings.isActiveAIConfigured && !found.isEmpty {
            let cfg = PlayerSettingsManager.readAIConfigSnapshot()
            if let decision = await AIService.shared.chooseBestCandidate(
                fileName: video.fileName,
                durationSeconds: video.durationSeconds,
                candidates: found,
                config: cfg
            ) {
                aiRecommendedIndex = decision.bestIndex
                if let reason = decision.reason, !reason.isEmpty {
                    aiReasonText = "\(settings.selectedAIProvider.shortBadge): \(reason)"
                }
            } else {
                statusMessage = "ИИ не смог ответить — выберите ролик вручную из списка ниже."
            }
        }
        isAskingAI = false
    }

    private func applyMatch(youtubeID: String) async {
        isApplying = true
        statusMessage = nil
        await folderManager.applyManualYouTubeMatch(for: video, youtubeID: youtubeID)
        isApplying = false
        dismiss()
    }
}
