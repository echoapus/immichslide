import SwiftUI
import SlideCore

struct AlbumPickerView: View {
    let source: any PhotoSource
    let initialSelection: [String]
    let settings: SlideshowSettings
    let onStart: ([String]) -> Void
    let onSettingsChange: (SlideshowSettings) -> Void
    let onOpenConnection: () -> Void

    @State private var albums: [Album] = []
    @State private var selectedIDs: Set<String>
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showingSettings = false

    private let columns = [
        GridItem(.adaptive(minimum: 320, maximum: 400), spacing: 40)
    ]

    init(
        source: any PhotoSource,
        initialSelection: [String],
        settings: SlideshowSettings,
        onStart: @escaping ([String]) -> Void,
        onSettingsChange: @escaping (SlideshowSettings) -> Void,
        onOpenConnection: @escaping () -> Void
    ) {
        self.source = source
        self.initialSelection = initialSelection
        self.settings = settings
        self.onStart = onStart
        self.onSettingsChange = onSettingsChange
        self.onOpenConnection = onOpenConnection
        _selectedIDs = State(initialValue: Set(initialSelection))
    }

    var body: some View {
        VStack(spacing: 32) {
            header
                .focusSection()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusSection()
        }
        .padding(48)
        .task {
            await loadAlbums()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                initialSettings: settings,
                onChange: onSettingsChange,
                onClose: { showingSettings = false }
            )
        }
    }

    private var header: some View {
        HStack(spacing: 24) {
            Text("選擇相簿")
                .font(.largeTitle)
                .bold()

            Spacer()

            Button("設定") {
                showingSettings = true
            }

            Button("連線設定", action: onOpenConnection)

            Button("開始播放") {
                let ordered = albums.map(\.id).filter { selectedIDs.contains($0) }
                onStart(ordered)
            }
            .disabled(isLoading || errorMessage != nil || selectedIDs.isEmpty)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView("載入相簿中…")
        } else if let errorMessage {
            VStack(spacing: 24) {
                Text(errorMessage)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                Button("重試") {
                    Task { await loadAlbums() }
                }
            }
        } else if albums.isEmpty {
            VStack(spacing: 24) {
                Text("沒有可用的相簿")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Button("重新整理") {
                    Task { await loadAlbums() }
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 40) {
                    ForEach(albums) { album in
                        AlbumCell(
                            album: album,
                            isSelected: selectedIDs.contains(album.id),
                            source: source,
                            onToggle: { toggleSelection(album.id) }
                        )
                    }
                }
                .padding(.vertical, 16)
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func loadAlbums() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await source.albums()
            albums = loaded
            let validIDs = Set(loaded.map(\.id))
            selectedIDs = selectedIDs.intersection(validIDs)
        } catch let error as ImmichError {
            errorMessage = switch error {
            case .hostUnreachable:
                "無法連線至伺服器，請檢查網路或 Tailscale 連線。"
            case .unauthorized, .forbidden:
                "API 金鑰驗證失敗或權限不足，請檢查連線設定。"
            default:
                "無法載入相簿清單，請稍後再試。"
            }
        } catch {
            errorMessage = "無法載入相簿清單，請稍後再試。"
        }
    }
}

private struct AlbumCell: View {
    let album: Album
    let isSelected: Bool
    let source: any PhotoSource
    let onToggle: () -> Void

    @State private var coverImage: DecodedImage?

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let coverImage {
                            Image(coverImage.cgImage, scale: 1, label: Text(album.name))
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.gray.opacity(0.25)
                                .overlay {
                                    Image(systemName: "photo.on.rectangle")
                                        .font(.largeTitle)
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .frame(height: 200)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white, .blue)
                            .padding(12)
                    }
                }

                Text(album.name)
                    .font(.headline)
                    .lineLimit(1)

                Text("\(album.assetCount) 個項目")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 4)
            }
        }
        .buttonStyle(.card)
        .task(id: album.coverAssetID) {
            guard let coverID = album.coverAssetID else { return }
            do {
                let data = try await source.imageData(assetID: coverID, size: .thumbnail)
                guard !Task.isCancelled else { return }
                coverImage = try await ImageDecoder.decode(data)
            } catch {
                // Cover load failure is non-fatal; keep placeholder.
            }
        }
    }
}
