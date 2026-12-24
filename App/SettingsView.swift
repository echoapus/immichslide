import SwiftUI
import SlideCore

struct SettingsView: View {
    @State private var settings: SlideshowSettings
    let onChange: (SlideshowSettings) -> Void
    let onClose: (() -> Void)?

    init(
        initialSettings: SlideshowSettings,
        onChange: @escaping (SlideshowSettings) -> Void,
        onClose: (() -> Void)? = nil
    ) {
        _settings = State(initialValue: initialSettings)
        self.onChange = onChange
        self.onClose = onClose
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("切換間隔", selection: $settings.intervalSeconds) {
                    ForEach(SlideshowSettings.intervalChoices, id: \.self) { seconds in
                        Text(intervalLabel(seconds)).tag(seconds)
                    }
                }

                Picker("播放順序", selection: $settings.order) {
                    Text("隨機播放").tag(PlaybackOrder.shuffled)
                    Text("依序播放").tag(PlaybackOrder.sequential)
                }

                Toggle("顯示拍攝日期", isOn: $settings.showsDate)

                Picker("直向照片顯示方式", selection: $settings.portraitMode) {
                    Text("單張置中（黑邊）").tag(PortraitMode.single)
                    Text("雙張並排拼貼").tag(PortraitMode.collage)
                }

                Picker("圖片畫質", selection: $settings.quality) {
                    Text("預覽（較省頻寬、切換較快）").tag(ImageQuality.preview)
                    Text("原始檔案").tag(ImageQuality.original)
                }
            }
            .navigationTitle("幻燈片設定")
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("關閉", action: onClose)
                    }
                }
            }
        }
        .onChange(of: settings) { _, newValue in
            ConfigStore.saveSettings(newValue)
            onChange(newValue)
        }
    }

    private func intervalLabel(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds) 秒"
        }
        return "\(seconds / 60) 分鐘"
    }
}
