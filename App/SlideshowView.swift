import SwiftUI
import UIKit
import SlideCore

struct SlideshowView: View {
    @State private var player: SlideshowPlayer<DecodedImage>
    @State private var settings: SlideshowSettings
    @State private var showingSettings = false
    @State private var cornerIndex = 0

    let onSettingsChange: (SlideshowSettings) -> Void
    let onExit: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hant_TW")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()

    init(
        source: any PhotoSource,
        albumIDs: [String],
        initialSettings: SlideshowSettings,
        onSettingsChange: @escaping (SlideshowSettings) -> Void,
        onExit: @escaping () -> Void
    ) {
        _player = State(
            initialValue: SlideshowPlayer(
                source: source,
                albumIDs: albumIDs,
                settings: initialSettings,
                decode: ImageDecoder.decode
            )
        )
        _settings = State(initialValue: initialSettings)
        self.onSettingsChange = onSettingsChange
        self.onExit = onExit
    }

    var body: some View {
        ZStack {
            playbackLayer
                .focusable(!player.isEmpty && player.failure == nil)
                .onTapGesture {
                    guard player.frame != nil, !player.isEmpty else { return }
                    player.togglePause()
                }
                .onMoveCommand { direction in
                    guard player.frame != nil, !player.isEmpty else { return }
                    switch direction {
                    case .left:
                        player.previous()
                    case .right:
                        player.next()
                    case .up, .down:
                        showingSettings = true
                    @unknown default:
                        break
                    }
                }

            if player.isEmpty {
                emptyState
            } else if let failure = player.failure {
                failureState(failure)
            } else if player.frame == nil {
                ProgressView("載入照片中…")
                    .tint(.white)
            }

            if player.isPaused && player.frame != nil {
                pauseIndicator
            }

            if player.isOffline {
                offlineNotice
            }

        }
        .animation(.easeInOut(duration: 0.6), value: player.frame?.id)
        .onPlayPauseCommand {
            guard player.frame != nil, !player.isEmpty, player.failure == nil else { return }
            player.togglePause()
        }
        .onExitCommand { exitSlideshow() }
        .onAppear {
            player.start()
            updateIdleTimer()
        }
        .onDisappear {
            // Presenting the settings sheet must not stop playback.
            guard !showingSettings else { return }
            player.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                initialSettings: settings,
                onChange: { newSettings in
                    settings = newSettings
                    player.apply(newSettings)
                    onSettingsChange(newSettings)
                },
                onClose: { showingSettings = false }
            )
        }
        .onChange(of: player.isPaused) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: player.isEmpty) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: player.failure) { _, _ in
            updateIdleTimer()
        }
        .task(id: settings.showsDate) {
            guard settings.showsDate else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { break }
                cornerIndex = (cornerIndex + 1) % 4
            }
        }
    }

    private var playbackLayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let frame = player.frame {
                slideContent(for: frame)
                    .id(frame.id)
                    .transition(.opacity)

                if settings.showsDate, let dateText = formattedDate(for: frame.slide) {
                    dateOverlay(dateText)
                }
            }
        }
    }

    @ViewBuilder
    private func slideContent(for frame: SlideshowPlayer<DecodedImage>.Frame) -> some View {
        switch frame.pictures.count {
        case 2:
            HStack(spacing: 0) {
                pictureView(frame.pictures[0])
                pictureView(frame.pictures[1])
            }
            .ignoresSafeArea()
        case 1:
            pictureView(frame.pictures[0])
                .ignoresSafeArea()
        default:
            EmptyView()
        }
    }

    private func pictureView(_ picture: DecodedImage) -> some View {
        Image(picture.cgImage, scale: 1, label: Text(""))
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formattedDate(for slide: Slide) -> String? {
        let dates = slide.photos.compactMap(\.capturedAt)
        guard !dates.isEmpty else { return nil }
        let formatted = dates.map { Self.dateFormatter.string(from: $0) }
        if formatted.count == 2, formatted[0] == formatted[1] {
            return formatted[0]
        }
        return formatted.joined(separator: " / ")
    }

    private func dateOverlay(_ text: String) -> some View {
        let alignment: Alignment = switch cornerIndex {
        case 0: .bottomTrailing
        case 1: .bottomLeading
        case 2: .topTrailing
        default: .topLeading
        }

        return Text(text)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(.white)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    private var pauseIndicator: some View {
        Label("已暫停", systemImage: "pause.fill")
            .font(.headline)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.black.opacity(0.65), in: Capsule())
            .foregroundStyle(.white)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var offlineNotice: some View {
        Label("網路連線中斷，正在嘗試重新連線…", systemImage: "wifi.slash")
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.red.opacity(0.75), in: Capsule())
            .foregroundStyle(.white)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var emptyState: some View {
        VStack(spacing: 24) {
            Text("所選相簿中沒有可播放的照片")
                .font(.title2)
                .foregroundStyle(.white)
            Button("返回選擇相簿", action: exitSlideshow)
        }
    }

    private func failureState(_ error: ImmichError) -> some View {
        let message = switch error {
        case .hostUnreachable:
            "無法連線至伺服器，請確認網路與 Tailscale 連線狀態。"
        case .unauthorized, .forbidden:
            "API 金鑰無效或權限不足，請檢查連線設定。"
        default:
            "載入照片時發生錯誤，請稍後再試。"
        }

        return VStack(spacing: 24) {
            Text(message)
                .font(.title2)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            HStack(spacing: 24) {
                Button("重試") {
                    if player.frame != nil {
                        player.apply(settings)
                    } else {
                        player.stop()
                        player.start()
                    }
                }
                Button("返回選擇相簿", action: exitSlideshow)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.7))
    }

    private func exitSlideshow() {
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        onExit()
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = !player.isPaused && !player.isEmpty && player.failure == nil
    }
}
