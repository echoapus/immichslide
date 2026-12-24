import SwiftUI
import SlideCore

struct ConnectionView: View {
    let existingConfig: ServerConfig?
    let onSaved: (ServerConfig) -> Void
    let onCancel: (() -> Void)?

    @State private var serverAddress: String
    @State private var apiKey = ""
    @State private var isTesting = false
    @State private var testedPair: TestedPair?
    @State private var statusMessage: String?
    @State private var isError = false

    private struct TestedPair: Equatable {
        let address: String
        let key: String
    }

    init(
        existingConfig: ServerConfig?,
        onSaved: @escaping (ServerConfig) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.existingConfig = existingConfig
        self.onSaved = onSaved
        self.onCancel = onCancel
        _serverAddress = State(initialValue: existingConfig?.baseURL.absoluteString ?? "")
    }

    private var trimmedAddress: String {
        serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var addressChanged: Bool {
        guard let existingConfig else { return true }
        return trimmedAddress != existingConfig.baseURL.absoluteString
    }

    private var effectiveKey: String {
        if trimmedKey.isEmpty, !addressChanged, let existingConfig {
            return existingConfig.apiKey
        }
        return trimmedKey
    }

    private var canTest: Bool {
        !trimmedAddress.isEmpty && !effectiveKey.isEmpty
    }

    private var canSave: Bool {
        guard !isTesting, let testedPair else { return false }
        return testedPair == TestedPair(address: trimmedAddress, key: effectiveKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            Text("連線設定")
                .font(.largeTitle)
                .bold()

            VStack(alignment: .leading, spacing: 12) {
                Text("Immich 伺服器位址")
                    .font(.headline)
                TextField("http://100.x.x.x:2283", text: $serverAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isTesting)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("API 金鑰")
                    .font(.headline)
                SecureField(
                    existingConfig != nil && !addressChanged
                        ? "留空將沿用已儲存的金鑰"
                        : "請輸入 API 金鑰",
                    text: $apiKey
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isTesting)

                if existingConfig != nil {
                    Text(
                        addressChanged
                            ? "伺服器位址已變更，請重新輸入 API 金鑰。"
                            : "留空將沿用已儲存的金鑰；基於安全考量，不會顯示原有金鑰。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(isError ? .red : .green)
            }

            HStack(spacing: 24) {
                // Stays enabled while testing so the remote's focus is not lost.
                Button(isTesting ? "測試中…" : "測試連線") {
                    guard !isTesting else { return }
                    isTesting = true
                    Task { await testConnection() }
                }
                .disabled(!canTest)

                Button("儲存") {
                    saveConnection()
                }
                .disabled(!canSave)

                if let onCancel {
                    Button("取消", action: onCancel)
                }
            }
        }
        .padding(60)
        .frame(maxWidth: 900)
        .onExitCommand(perform: onCancel)
        .onChange(of: serverAddress) { _, _ in
            invalidateTest()
        }
        .onChange(of: apiKey) { _, _ in
            invalidateTest()
        }
    }

    private func invalidateTest() {
        testedPair = nil
        statusMessage = nil
        isError = false
    }

    private func testConnection() async {
        statusMessage = nil
        isError = false
        defer { isTesting = false }

        let currentAddress = trimmedAddress
        let currentKey = effectiveKey

        do {
            let url = try ImmichClient.normalizedURL(currentAddress)
            let client = ImmichClient(config: ServerConfig(baseURL: url, apiKey: currentKey))
            try await client.testConnection()
            testedPair = TestedPair(address: currentAddress, key: currentKey)
            statusMessage = "連線成功，API 金鑰驗證通過。"
            isError = false
        } catch let error as ImmichError {
            testedPair = nil
            isError = true
            statusMessage = message(for: error)
        } catch {
            testedPair = nil
            isError = true
            statusMessage = "連線失敗，請稍後再試。"
        }
    }

    private func saveConnection() {
        do {
            let url = try ImmichClient.normalizedURL(trimmedAddress)
            let config = ServerConfig(baseURL: url, apiKey: effectiveKey)
            try ConfigStore.saveConfig(config)
            onSaved(config)
        } catch let error as ImmichError {
            isError = true
            statusMessage = message(for: error)
        } catch {
            isError = true
            statusMessage = "儲存設定失敗，請再試一次。"
        }
    }

    private func message(for error: ImmichError) -> String {
        switch error {
        case .invalidURL:
            "伺服器位址格式無效，請輸入完整網址（例如 http://192.168.1.10:2283）。"
        case .hostUnreachable:
            "找不到伺服器或無法連線，請確認網址正確，並檢查 Apple TV 與伺服器上的 Tailscale 是否已開啟連線。"
        case .unauthorized:
            "API 金鑰無效，請確認金鑰是否輸入正確。"
        case .forbidden:
            "API 金鑰權限不足，請確認已啟用 album.read、asset.read、asset.view（若使用原圖畫質，另需 asset.download）。"
        case .server(let status):
            "伺服器發生錯誤（HTTP \(status)），請稍後再試。"
        case .badResponse:
            "伺服器回應格式異常，請確認 Immich 伺服器版本與位址。"
        }
    }
}
