import Foundation

public struct ServerConfig: Equatable, Sendable {
    public var baseURL: URL
    public var apiKey: String

    public init(baseURL: URL, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public struct Album: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let assetCount: Int
    public let coverAssetID: String?

    public init(id: String, name: String, assetCount: Int, coverAssetID: String?) {
        self.id = id
        self.name = name
        self.assetCount = assetCount
        self.coverAssetID = coverAssetID
    }
}

public struct Photo: Identifiable, Hashable, Sendable {
    public let id: String
    public let width: Int?
    public let height: Int?
    /// Immich `localDateTime`: wall-clock time at capture, encoded as UTC. Format it with the UTC time zone.
    public let capturedAt: Date?

    public init(id: String, width: Int?, height: Int?, capturedAt: Date?) {
        self.id = id
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
    }

    public var isPortrait: Bool {
        guard let width, let height else { return false }
        return height > width
    }
}

public enum ImageSize: Sendable {
    case thumbnail, preview, original
}

public enum ImmichError: Error, Equatable {
    case invalidURL
    /// DNS failure, refused connection, timeout or offline.
    case hostUnreachable
    /// HTTP 401: the API key is wrong.
    case unauthorized
    /// HTTP 403: the API key lacks a permission.
    case forbidden
    case server(status: Int)
    case badResponse
}

public protocol PhotoSource: Sendable {
    /// Pings the server, then verifies the API key.
    func testConnection() async throws
    func albums() async throws -> [Album]
    /// All photos (no videos) in any of the albums, without duplicates.
    func photos(inAlbums albumIDs: [String]) async throws -> [Photo]
    func imageData(assetID: String, size: ImageSize) async throws -> Data
}

public enum PlaybackOrder: String, Codable, Sendable, CaseIterable {
    case shuffled, sequential
}

public enum PortraitMode: String, Codable, Sendable, CaseIterable {
    case single, collage
}

public enum ImageQuality: String, Codable, Sendable, CaseIterable {
    case preview, original
}

public struct SlideshowSettings: Codable, Equatable, Sendable {
    public static let intervalChoices = [3, 5, 10, 15, 30, 60, 120, 300]

    public var intervalSeconds = 10
    public var order = PlaybackOrder.shuffled
    public var showsDate = false
    public var portraitMode = PortraitMode.single
    public var quality = ImageQuality.preview

    public init() {}
}

public enum Slide: Equatable, Sendable {
    case single(Photo)
    case pair(Photo, Photo)

    public var photos: [Photo] {
        switch self {
        case .single(let photo): [photo]
        case .pair(let left, let right): [left, right]
        }
    }
}
