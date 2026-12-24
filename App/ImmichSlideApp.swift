import SwiftUI
import SlideCore

@main
struct ImmichSlideApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

private enum AppRoute {
    case connection
    case albums
    case slideshow
}

private struct RootView: View {
    @State private var config: ServerConfig?
    @State private var client: ImmichClient?
    @State private var albumIDs: [String]
    @State private var settings: SlideshowSettings
    @State private var route: AppRoute

    init() {
        let loadedConfig = ConfigStore.loadConfig()
        let loadedAlbums = ConfigStore.loadAlbumIDs()
        let loadedSettings = ConfigStore.loadSettings()

        _config = State(initialValue: loadedConfig)
        _client = State(initialValue: loadedConfig.map { ImmichClient(config: $0) })
        _albumIDs = State(initialValue: loadedAlbums)
        _settings = State(initialValue: loadedSettings)

        if loadedConfig == nil {
            _route = State(initialValue: .connection)
        } else if loadedAlbums.isEmpty {
            _route = State(initialValue: .albums)
        } else {
            _route = State(initialValue: .slideshow)
        }
    }

    var body: some View {
        Group {
            switch route {
            case .connection:
                ConnectionView(
                    existingConfig: config,
                    onSaved: { newConfig in
                        if config?.baseURL != newConfig.baseURL {
                            albumIDs = []
                            ConfigStore.saveAlbumIDs([])
                        }
                        config = newConfig
                        client = ImmichClient(config: newConfig)
                        route = .albums
                    },
                    onCancel: config == nil ? nil : {
                        route = .albums
                    }
                )
            case .albums:
                if let client {
                    AlbumPickerView(
                        source: client,
                        initialSelection: albumIDs,
                        settings: settings,
                        onStart: { selectedIDs in
                            albumIDs = selectedIDs
                            ConfigStore.saveAlbumIDs(selectedIDs)
                            route = .slideshow
                        },
                        onSettingsChange: { newSettings in
                            settings = newSettings
                        },
                        onOpenConnection: {
                            route = .connection
                        }
                    )
                }
            case .slideshow:
                if let client, !albumIDs.isEmpty {
                    SlideshowView(
                        source: client,
                        albumIDs: albumIDs,
                        initialSettings: settings,
                        onSettingsChange: { newSettings in
                            settings = newSettings
                        },
                        onExit: {
                            route = .albums
                        }
                    )
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
