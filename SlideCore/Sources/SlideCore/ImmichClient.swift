import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ImmichClient: PhotoSource {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let baseURL: URL
    private let apiKey: String
    private let fetch: Fetch

    public init(config: ServerConfig, fetch: Fetch? = nil) {
        baseURL = config.baseURL
        apiKey = config.apiKey
        if let fetch {
            self.fetch = fetch
        } else {
            let delegate = RedirectGuard()
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = 30
            configuration.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
            let session = ManagedSession(configuration: configuration, delegate: delegate)
            self.fetch = { request in try await session.value.data(for: request) }
        }
    }

    public static func normalizedURL(_ text: String) throws -> URL {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ImmichError.invalidURL }
        let candidate = value.contains("://") ? value : "http://\(value)"
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { throw ImmichError.invalidURL }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path == "/api" { path = "" }
        else if path.hasSuffix("/api") { path.removeLast(4) }
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        components.scheme = scheme
        guard let url = components.url else { throw ImmichError.invalidURL }
        return url
    }

    public func testConnection() async throws {
        let ping = try await request(path: "server/ping", authenticated: false)
        guard (try? JSONSerialization.jsonObject(with: ping) as? [String: Any])?["res"] as? String == "pong" else { throw ImmichError.badResponse }
        _ = try await albums()
    }

    public func albums() async throws -> [Album] {
        let data = try await request(path: "albums")
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw ImmichError.badResponse }
        return try rows.map { row in
            guard let id = row["id"] as? String, let name = row["albumName"] as? String,
                  let assetCount = row["assetCount"] as? Int,
                  let coverValue = row["albumThumbnailAssetId"], coverValue is NSNull || coverValue is String else {
                throw ImmichError.badResponse
            }
            return Album(id: id, name: name, assetCount: assetCount, coverAssetID: coverValue as? String)
        }
    }

    public func photos(inAlbums albumIDs: [String]) async throws -> [Photo] {
        guard !albumIDs.isEmpty else { return [] }
        var cursor: String?
        var seenCursors = Set<String>()
        var seenIDs = Set<String>()
        var result: [Photo] = []
        var pages = 0
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter(); standard.formatOptions = [.withInternetDateTime]
        repeat {
            try Task.checkCancellation()
            // shortcut: pages capped at 1000 (1M assets) against a server that never ends its cursors, raise if libraries grow past that.
            guard pages < 1000 else { throw ImmichError.badResponse }
            pages += 1
            let filter: [String: Any] = ["albumIds": ["any": albumIDs], "type": ["eq": "IMAGE"]]
            var body: [String: Any] = ["filter": filter, "size": 1000, "withExif": true]
            if let cursor { body["cursor"] = cursor }
            let data = try await request(path: "search/metadata", method: "POST", body: body)
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let assets = root["assets"] as? [String: Any],
                  let items = assets["items"] as? [[String: Any]] else { throw ImmichError.badResponse }
            for item in items {
                guard let id = item["id"] as? String else { throw ImmichError.badResponse }
                if seenIDs.insert(id).inserted {
                    result.append(Photo(id: id, width: item["width"] as? Int, height: item["height"] as? Int,
                                        capturedAt: (item["localDateTime"] as? String).flatMap { fractional.date(from: $0) ?? standard.date(from: $0) }))
                }
            }
            guard let nextValue = assets["nextCursor"] else { cursor = nil; continue }
            if nextValue is NSNull { cursor = nil; continue }
            guard let next = nextValue as? String else { throw ImmichError.badResponse }
            if next.isEmpty { cursor = nil; continue }
            guard seenCursors.insert(next).inserted else { throw ImmichError.badResponse }
            cursor = next
        } while cursor != nil
        return result
    }

    public func imageData(assetID: String, size: ImageSize) async throws -> Data {
        // The id goes into the URL path: anything but letters, digits and "-" could change the request target.
        guard !assetID.isEmpty, assetID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw ImmichError.badResponse
        }
        let path: String
        switch size {
        case .thumbnail: path = "assets/\(assetID)/thumbnail?size=thumbnail"
        case .preview: path = "assets/\(assetID)/thumbnail?size=preview"
        case .original: path = "assets/\(assetID)/original"
        }
        return try await request(path: path)
    }

    private func request(path: String, method: String = "GET", body: [String: Any]? = nil, authenticated: Bool = true) async throws -> Data {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let route = URLComponents(string: path) else { throw ImmichError.invalidURL }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/\(components.path.isEmpty ? "" : components.path + "/")api/\(route.path)"
        components.query = route.query
        guard let url = components.url else { throw ImmichError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        if authenticated { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            catch { throw ImmichError.badResponse }
        }
        do {
            let (data, response) = try await fetch(request)
            guard let http = response as? HTTPURLResponse else { throw ImmichError.badResponse }
            switch http.statusCode {
            case 200..<300: return data
            case 401: throw ImmichError.unauthorized
            case 403: throw ImmichError.forbidden
            default: throw ImmichError.server(status: http.statusCode)
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if Task.isCancelled { throw CancellationError() }
            if let error = error as? ImmichError { throw error }
            if let error = error as? URLError, [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotLoadFromNetwork, .dataNotAllowed].contains(error.code) { throw ImmichError.hostUnreachable }
            throw ImmichError.badResponse
        }
    }

}

#if canImport(FoundationNetworking)
private typealias RedirectCompletion = (URLRequest?) -> Void
#else
private typealias RedirectCompletion = @Sendable (URLRequest?) -> Void
#endif
private final class ManagedSession: Sendable {
    let value: URLSession
    init(configuration: URLSessionConfiguration, delegate: RedirectGuard) { value = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil) }
    deinit { value.finishTasksAndInvalidate() }
}
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping RedirectCompletion) {
        completionHandler(nil)
    }
}
