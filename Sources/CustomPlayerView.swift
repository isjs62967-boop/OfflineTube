import AVFoundation
import Combine
import Photos
import SwiftUI
import UIKit

// MARK: - Orientation Helper

enum OrientationManager {
    @MainActor
    static func setOrientation(_ mask: UIInterfaceOrientationMask, rotateTo target: UIInterfaceOrientationMask? = nil) {
        AppDelegate.orientationLock = mask

        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }

        let targetMask = target ?? mask
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: targetMask)
        windowScene.requestGeometryUpdate(preferences) { _ in }

        for window in windowScene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

// MARK: - Pure AVPlayer + AVPlayerLayer Controller (Strictly 1.0x Rate, PhotoKit Direct Playback)

@MainActor
final class CustomPlayerController: ObservableObject {
    let player: AVPlayer

    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isBuffering: Bool = false
    @Published var isScrubbing: Bool = false

    /// Called when the current video finishes playing to the end (used for loop / auto-advance in WatchView).
    var onPlaybackEnded: (() -> Void)?

    private var timeObserverToken: Any?
    private var rateObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endPlaybackObserver: NSObjectProtocol?
    private var currentSource: VideoSource?
    private var activePhotoRequestID: PHImageRequestID = PHInvalidImageRequestID
    private var tempFallbackFileURL: URL?

    init() {
        self.player = AVPlayer()
        self.player.defaultRate = 1.0
        self.player.actionAtItemEnd = .pause
        configureAudioSession()
        installObservers()
    }

    deinit {
        if activePhotoRequestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(activePhotoRequestID)
        }
        if let tempURL = tempFallbackFileURL {
            try? FileManager.default.removeItem(at: tempURL)
        }
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        if let endObserver = endPlaybackObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        rateObservation?.invalidate()
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        player.pause()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func cancelPendingPhotoRequests() {
        if activePhotoRequestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(activePhotoRequestID)
            activePhotoRequestID = PHInvalidImageRequestID
        }
    }

    private func cleanupTempFallbackFile() {
        if let tempURL = tempFallbackFileURL {
            try? FileManager.default.removeItem(at: tempURL)
            tempFallbackFileURL = nil
        }
    }

    func load(source: VideoSource, autoplay: Bool = true) {
        if currentSource == source {
            if autoplay && !isPlaying {
                play()
            }
            return
        }

        cancelPendingPhotoRequests()
        cleanupTempFallbackFile()

        currentSource = source
        currentTime = 0
        duration = 0

        if let endObserver = endPlaybackObserver {
            NotificationCenter.default.removeObserver(endObserver)
            endPlaybackObserver = nil
        }

        switch source {
        case .localFile(let url):
            let item = AVPlayerItem(url: url)
            attach(playerItem: item, autoplay: autoplay)

        case .photoLibrary(let localIdentifier):
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
            guard let phAsset = fetchResult.firstObject else {
                isBuffering = false
                return
            }

            isBuffering = true
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.isNetworkAccessAllowed = true

            let requestedSource = source
            // Primary zero-copy playback directly from Photos library via requestPlayerItem
            activePhotoRequestID = PHImageManager.default().requestPlayerItem(
                forVideo: phAsset,
                options: options
            ) { [weak self] playerItem, info in
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                Task { @MainActor [weak self] in
                    guard let self, !isCancelled, self.currentSource == requestedSource else { return }
                    self.activePhotoRequestID = PHInvalidImageRequestID

                    if let playerItem {
                        self.isBuffering = false
                        self.attach(playerItem: playerItem, autoplay: autoplay)
                    } else {
                        // Safe fallback via PHAssetResourceManager (e.g. if video is stored in iCloud)
                        self.loadViaAssetResourceManagerFallback(
                            asset: phAsset,
                            requestedSource: requestedSource,
                            autoplay: autoplay
                        )
                    }
                }
            }
        }
    }

    private func loadViaAssetResourceManagerFallback(
        asset: PHAsset,
        requestedSource: VideoSource,
        autoplay: Bool
    ) {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let videoResource = resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo })
                ?? resources.first else {
            isBuffering = false
            return
        }

        let ext = (videoResource.originalFilename as NSString).pathExtension
        let safeExt = ext.isEmpty ? "mp4" : ext
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("offlinetube_icloud_\(UUID().uuidString).\(safeExt)")
        tempFallbackFileURL = tempURL

        let resourceOptions = PHAssetResourceRequestOptions()
        resourceOptions.isNetworkAccessAllowed = true

        PHAssetResourceManager.default().writeData(
            for: videoResource,
            toFile: tempURL,
            options: resourceOptions
        ) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.currentSource == requestedSource else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return
                }
                self.isBuffering = false

                if error == nil, FileManager.default.fileExists(atPath: tempURL.path) {
                    let item = AVPlayerItem(url: tempURL)
                    self.attach(playerItem: item, autoplay: autoplay)
                } else {
                    self.cleanupTempFallbackFile()
                }
            }
        }
    }

    private func attach(playerItem item: AVPlayerItem, autoplay: Bool) {
        player.replaceCurrentItem(with: item)
        player.defaultRate = 1.0

        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if item.status == .readyToPlay {
                    let secs = CMTimeGetSeconds(item.duration)
                    if secs.isFinite && secs > 0 {
                        self.duration = secs
                    }
                }
            }
        }

        endPlaybackObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.player.pause()
                self.onPlaybackEnded?()
            }
        }

        Task {
            if let loadedDuration = try? await item.asset.load(.duration) {
                let secs = CMTimeGetSeconds(loadedDuration)
                if secs.isFinite && secs > 0 {
                    self.duration = secs
                }
            }
        }

        if autoplay {
            play()
        }
    }

    private func installObservers() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing else { return }
                let secs = CMTimeGetSeconds(time)
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                }
                if self.duration <= 0, let item = self.player.currentItem {
                    let itemDuration = CMTimeGetSeconds(item.duration)
                    if itemDuration.isFinite && itemDuration > 0 {
                        self.duration = itemDuration
                    }
                }
            }
        }

        // Enforce strictly 1.0x playback speed at all times (never 2x)
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if player.rate != 0 && abs(player.rate - 1.0) > 0.001 {
                    player.rate = 1.0
                }
                self.isPlaying = player.rate > 0
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBuffering = (player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                self.isPlaying = (player.timeControlStatus == .playing)
            }
        }
    }

    func play() {
        if duration > 0 && currentTime >= duration - 0.3 {
            seek(to: 0)
        }
        player.defaultRate = 1.0
        player.playImmediately(atRate: 1.0)
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func skip(by deltaSeconds: Double) {
        let target = max(0, min(duration > 0 ? duration : currentTime + deltaSeconds, currentTime + deltaSeconds))
        seek(to: target)
    }

    func seek(to seconds: Double) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

// MARK: - UIViewRepresentable (Pure AVPlayerLayer, No AVPlayerViewController)

private final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        guard let avLayer = layer as? AVPlayerLayer else {
            fatalError("Expected AVPlayerLayer")
        }
        return avLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct AVPlayerLayerRepresentable: UIViewRepresentable {
    let player: AVPlayer
    let fillScreen: Bool

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        let targetGravity: AVLayerVideoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != targetGravity {
            uiView.playerLayer.videoGravity = targetGravity
        }
    }
}

// MARK: - CustomPlayerView with Minimalist Overlay, Player Settings & Fullscreen Landscape

struct CustomPlayerView: View {
    @ObservedObject var controller: CustomPlayerController
    @EnvironmentObject private var settings: PlayerSettingsManager

    let title: String
    @Binding var isFullscreen: Bool

    @State private var showControls: Bool = true
    @State private var showingSettingsSheet: Bool = false
    @State private var hideControlsWorkItem: DispatchWorkItem?
    @State private var scrubValue: Double = 0

    var body: some View {
        ZStack {
            Color.black

            AVPlayerLayerRepresentable(
                player: controller.player,
                fillScreen: settings.fillScreen
            )
            .ignoresSafeArea(isFullscreen ? .all : [])

            // Transparent interaction surface: single tap toggles controls, long press explicitly does nothing (strictly 1.0x)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleControlsVisibility()
                }
                .onLongPressGesture(minimumDuration: 0.25, perform: {})

            if controller.isBuffering {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(1.25)
            }

            if showControls {
                controlsOverlay
                    .transition(.opacity.animation(.easeInOut(duration: 0.2)))
            }
        }
        .sheet(isPresented: $showingSettingsSheet) {
            PlayerSettingsSheetView(showLibrarySection: false)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            updateIdleTimer()
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsWorkItem?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: controller.isPlaying) { playing in
            updateIdleTimer()
            if playing {
                scheduleAutoHide()
            } else {
                hideControlsWorkItem?.cancel()
                showControls = true
            }
        }
        .onChange(of: settings.keepScreenAwake) { _ in
            updateIdleTimer()
        }
        .onChange(of: settings.controlsAutoHideSeconds) { _ in
            scheduleAutoHide()
        }
    }

    private var controlsOverlay: some View {
        ZStack {
            Color.black.opacity(0.42)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                // Top bar: title (in fullscreen) + loop indicator + player settings gear + exit fullscreen
                HStack(spacing: 10) {
                    if isFullscreen {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }

                    Spacer()

                    if settings.loopVideo {
                        Button {
                            settings.loopVideo = false
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: "repeat.1")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(OfflineTubeTheme.accentRed)
                                .padding(8)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                        }
                        .accessibilityLabel("Повтор включён")
                    }

                    Button {
                        hideControlsWorkItem?.cancel()
                        showingSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(8)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Настройки плеера")

                    if isFullscreen {
                        Button {
                            exitFullscreen()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                                .padding(8)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                        }
                    }
                }
                .padding(.horizontal, isFullscreen ? 20 : 12)
                .padding(.top, isFullscreen ? 14 : 10)

                Spacer()

                // Center Transport Controls: -N sec | Play/Pause | +N sec
                HStack(spacing: isFullscreen ? 56 : 40) {
                    Button {
                        controller.skip(by: -Double(settings.seekIntervalSeconds))
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: settings.backwardIconName)
                            .font(.system(size: isFullscreen ? 32 : 26, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.black.opacity(0.35))
                            .clipShape(Circle())
                    }

                    Button {
                        controller.togglePlayPause()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isFullscreen ? 38 : 32, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: isFullscreen ? 72 : 62, height: isFullscreen ? 72 : 62)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Circle())
                    }

                    Button {
                        controller.skip(by: Double(settings.seekIntervalSeconds))
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: settings.forwardIconName)
                            .font(.system(size: isFullscreen ? 32 : 26, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.black.opacity(0.35))
                            .clipShape(Circle())
                    }
                }

                Spacer()

                // Bottom bar: Timecode, Interactive Slider, Fill/Fit quick toggle, Fullscreen Button
                VStack(spacing: 6) {
                    HStack(spacing: 12) {
                        Button {
                            settings.showRemainingTime.toggle()
                            scheduleAutoHide()
                        } label: {
                            Text(timecodeLabel)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            settings.fillScreen.toggle()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: settings.fillScreen
                                  ? "rectangle.arrowtriangle.2.inward"
                                  : "rectangle.arrowtriangle.2.outward")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(6)
                        }
                        .accessibilityLabel(settings.fillScreen ? "По размеру экрана" : "Заполнить экран")

                        Button {
                            if isFullscreen {
                                exitFullscreen()
                            } else {
                                enterFullscreen()
                            }
                        } label: {
                            Image(systemName: isFullscreen
                                  ? "arrow.down.right.and.arrow.up.left"
                                  : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(6)
                        }
                    }

                    Slider(
                        value: Binding(
                            get: {
                                controller.isScrubbing ? scrubValue : controller.currentTime
                            },
                            set: { newValue in
                                scrubValue = newValue
                            }
                        ),
                        in: 0...max(controller.duration, 1),
                        onEditingChanged: { editing in
                            controller.isScrubbing = editing
                            if editing {
                                scrubValue = controller.currentTime
                                hideControlsWorkItem?.cancel()
                            } else {
                                controller.seek(to: scrubValue)
                                scheduleAutoHide()
                            }
                        }
                    )
                    .tint(OfflineTubeTheme.accentRed)
                }
                .padding(.horizontal, isFullscreen ? 24 : 14)
                .padding(.bottom, isFullscreen ? 20 : 10)
            }
        }
    }

    private var timecodeLabel: String {
        let activeTime = controller.isScrubbing ? scrubValue : controller.currentTime
        if settings.showRemainingTime && controller.duration > 0 {
            let remaining = max(0, controller.duration - activeTime)
            return "-\(formatTime(remaining)) / \(formatTime(controller.duration))"
        }
        return "\(formatTime(activeTime)) / \(formatTime(controller.duration))"
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = controller.isPlaying && settings.keepScreenAwake
    }

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHide()
        } else {
            hideControlsWorkItem?.cancel()
        }
    }

    private func scheduleAutoHide() {
        hideControlsWorkItem?.cancel()
        let delay = settings.controlsAutoHideSeconds
        guard delay > 0, controller.isPlaying, !controller.isScrubbing, !showingSettingsSheet else { return }

        let workItem = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
        hideControlsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func enterFullscreen() {
        isFullscreen = true
        OrientationManager.setOrientation(.landscape, rotateTo: .landscapeRight)
    }

    private func exitFullscreen() {
        isFullscreen = false
        OrientationManager.setOrientation(.portrait, rotateTo: .portrait)
    }

    private func formatTime(_ seconds: Double) -> String {
        FormattingHelper.formatDuration(seconds) ?? "0:00"
    }
}

// MARK: - Player Settings Sheet (YouTube Dark Style)

struct PlayerSettingsSheetView: View {
    @EnvironmentObject private var settings: PlayerSettingsManager
    @EnvironmentObject private var folderManager: FolderManager
    @Environment(\.dismiss) private var dismiss

    var showLibrarySection: Bool = false

    @State private var isTestingAI: Bool = false
    @State private var aiTestResult: String?
    @State private var aiTestSucceeded: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section("Воспроизведение") {
                    Toggle(isOn: $settings.autoplayNext) {
                        Label("Автопереключение видео", systemImage: "play.circle")
                    }
                    .tint(OfflineTubeTheme.accentRed)

                    Toggle(isOn: $settings.loopVideo) {
                        Label("Повтор видео (зациклить)", systemImage: "repeat")
                    }
                    .tint(OfflineTubeTheme.accentRed)

                    Picker(selection: $settings.seekIntervalSeconds) {
                        ForEach(PlayerSettingsManager.availableSeekIntervals, id: \.self) { sec in
                            Text("\(sec) сек").tag(sec)
                        }
                    } label: {
                        Label("Шаг перемотки", systemImage: "goforward.10")
                    }

                    HStack {
                        Label("Ускорение 2x при удержании", systemImage: "gauge.with.dots.needle.33percent")
                        Spacer()
                        Text("Отключено (1.0x)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(OfflineTubeTheme.secondaryText)
                    }
                }
                .listRowBackground(OfflineTubeTheme.surface)

                Section("Экран и интерфейс") {
                    Toggle(isOn: $settings.fillScreen) {
                        Label("Заполнять экран (обрезка рамок)", systemImage: "rectangle.arrowtriangle.2.outward")
                    }
                    .tint(OfflineTubeTheme.accentRed)

                    Toggle(isOn: $settings.keepScreenAwake) {
                        Label("Не гасить экран при просмотре", systemImage: "sun.max")
                    }
                    .tint(OfflineTubeTheme.accentRed)

                    Toggle(isOn: $settings.showRemainingTime) {
                        Label("Показывать оставшееся время", systemImage: "clock.arrow.circlepath")
                    }
                    .tint(OfflineTubeTheme.accentRed)

                    Picker(selection: $settings.controlsAutoHideSeconds) {
                        ForEach(PlayerSettingsManager.availableAutoHideOptions, id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                    } label: {
                        Label("Автоскрытие кнопок", systemImage: "eye.slash")
                    }
                }
                .listRowBackground(OfflineTubeTheme.surface)

                Section {
                    Picker(selection: $settings.selectedAIProvider) {
                        ForEach(AIProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    } label: {
                        Label("ИИ-модель для обложек", systemImage: "sparkles")
                    }

                    if settings.selectedAIProvider == .gemini {
                        HStack {
                            SecureField("Gemini API ключ", text: $settings.geminiAPIKey)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Вставить") {
                                if let pasted = UIPasteboard.general.string {
                                    settings.geminiAPIKey = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(OfflineTubeTheme.accentRed)
                        }

                        TextField("Модель Gemini (напр. gemini-3.5-flash)", text: $settings.geminiModelName)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.footnote.monospaced())
                    } else if settings.selectedAIProvider == .deepseek {
                        HStack {
                            SecureField("DeepSeek API ключ", text: $settings.deepseekAPIKey)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Вставить") {
                                if let pasted = UIPasteboard.general.string {
                                    settings.deepseekAPIKey = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(OfflineTubeTheme.accentRed)
                        }

                        TextField("Модель DeepSeek (напр. deepseek-flash)", text: $settings.deepseekModelName)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.footnote.monospaced())
                    }

                    if settings.selectedAIProvider != .none {
                        Button {
                            Task {
                                isTestingAI = true
                                aiTestResult = nil
                                let snapshot = PlayerSettingsManager.readAIConfigSnapshot()
                                let res = await AIService.shared.testConnection(config: snapshot)
                                switch res {
                                case .success(let msg):
                                    aiTestSucceeded = true
                                    aiTestResult = msg
                                case .failure(let err):
                                    aiTestSucceeded = false
                                    aiTestResult = err.localizedDescription
                                }
                                isTestingAI = false
                            }
                        } label: {
                            HStack {
                                if isTestingAI {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                }
                                Text(isTestingAI ? "Проверка подключения..." : "Проверить API-ключ")
                            }
                            .foregroundColor(.white)
                        }
                        .disabled(isTestingAI || !settings.isActiveAIConfigured)

                        if let aiTestResult {
                            Text(aiTestResult)
                                .font(.caption)
                                .foregroundColor(aiTestSucceeded ? .green : .orange)
                        }
                    }
                } header: {
                    Text("ИИ-помощник (Gemini / DeepSeek)")
                } footer: {
                    Text("ИИ помогает точно определять обложки и ролики YouTube по нечётким именам файлов. API-ключи хранятся только локально на вашем iPhone.")
                }
                .listRowBackground(OfflineTubeTheme.surface)

                if showLibrarySection {
                    Section("Галерея и библиотека") {
                        Toggle(
                            isOn: Binding(
                                get: { settings.autoLoadAllGalleryVideos },
                                set: { newValue in
                                    settings.autoLoadAllGalleryVideos = newValue
                                    folderManager.setAutoGalleryEnabled(newValue)
                                }
                            )
                        ) {
                            Label("Автозагрузка всех видео из Галереи", systemImage: "photo.on.rectangle.angled")
                        }
                        .tint(OfflineTubeTheme.accentRed)

                        Button {
                            Task {
                                await folderManager.refresh()
                            }
                        } label: {
                            Label("Обновить библиотеку сейчас", systemImage: "arrow.clockwise")
                                .foregroundColor(.white)
                        }

                        if !folderManager.isPhotoAccessAuthorized {
                            Button {
                                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(settingsURL)
                                }
                            } label: {
                                Label("Открыть Настройки доступа к Фото", systemImage: "lock.open")
                                    .foregroundColor(OfflineTubeTheme.accentRed)
                            }
                        }
                    }
                    .listRowBackground(OfflineTubeTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(OfflineTubeTheme.background.ignoresSafeArea())
            .navigationTitle("Настройки плеера")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
