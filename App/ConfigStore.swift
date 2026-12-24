#if os(tvOS)
import Foundation
import CoreFoundation
import Security
import SlideCore

enum ConfigStore {
    private static let service = "ImmichSlide"
    private static let account = "api-key"
    private static let settingsKey = "slideshow-settings"
    private static let albumIDsKey = "selected-album-ids"

    static func loadConfig() -> ServerConfig? {
        guard let data = readConfig(), let stored = try? JSONDecoder().decode(StoredConfig.self, from: data),
              !stored.apiKey.isEmpty else { return nil }
        return ServerConfig(baseURL: stored.baseURL, apiKey: stored.apiKey)
    }

    static func saveConfig(_ config: ServerConfig) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        guard let data = try? JSONEncoder().encode(StoredConfig(baseURL: config.baseURL, apiKey: config.apiKey)) else { throw ImmichError.badResponse }
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item.merge(update) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func clearConfig() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: albumIDsKey)
    }

    static func loadSettings() -> SlideshowSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let settings = try? JSONDecoder().decode(SlideshowSettings.self, from: data) else { return SlideshowSettings() }
        return settings
    }

    static func saveSettings(_ settings: SlideshowSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: settingsKey)
    }

    static func loadAlbumIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: albumIDsKey) ?? []
    }

    static func saveAlbumIDs(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: albumIDsKey)
    }

    private struct StoredConfig: Codable { let baseURL: URL; let apiKey: String }

    private static func readConfig() -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return data
    }
}
#endif
