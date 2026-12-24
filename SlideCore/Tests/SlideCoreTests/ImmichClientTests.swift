import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import SlideCore

private func response(_ request: URLRequest, status: Int = 200, json: String = "[]") -> (Data, URLResponse) {
    (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private actor RequestPaths {
    private var values: [String] = []
    func append(_ value: String) { values.append(value) }
    func all() -> [String] { values }
}

@Test func normalizesServerURLs() throws {
    #expect(try ImmichClient.normalizedURL("  100.64.0.1:2283/api///  ").absoluteString == "http://100.64.0.1:2283")
    #expect(try ImmichClient.normalizedURL("immich.tailnet.ts.net").absoluteString == "http://immich.tailnet.ts.net")
    #expect(try ImmichClient.normalizedURL("https://immich.example/base/api/").absoluteString == "https://immich.example/base")
    for value in ["ftp://host", "https://user@host", "https://host/?x=1", "https://host/#fragment"] {
        do {
            _ = try ImmichClient.normalizedURL(value)
            Issue.record("Expected invalid URL: \(value)")
        } catch let error as ImmichError {
            #expect(error == .invalidURL)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

@Test func pingDoesNotSendAPIKey() async throws {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "secret")) { request in
        if request.url!.path.hasSuffix("/server/ping") { #expect(request.value(forHTTPHeaderField: "x-api-key") == nil) }
        else { #expect(request.value(forHTTPHeaderField: "x-api-key") == "secret") }
        return response(request, json: request.url!.path.hasSuffix("/server/ping") ? #"{"res":"pong"}"# : "[]")
    }
    try await client.testConnection()
}

@Test func mapsAuthenticationAndNetworkErrors() async {
    for (status, expected) in [(401, ImmichError.unauthorized), (403, ImmichError.forbidden)] {
        let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in response(request, status: status) }
        do {
            _ = try await client.albums()
            Issue.record("Expected HTTP error")
        } catch let error as ImmichError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
    let unreachable = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in
        throw URLError(.cannotFindHost)
    }
    do {
        _ = try await unreachable.albums()
        Issue.record("Expected unreachable error")
    } catch let error as ImmichError {
        #expect(error == .hostUnreachable)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
    let cancelled = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in throw URLError(.cancelled) }
    await #expect(throws: CancellationError.self) { try await cancelled.albums() }
    let cancellation = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in throw CancellationError() }
    await #expect(throws: CancellationError.self) { try await cancellation.albums() }
}

@Test func testConnectionRequestsPingThenAlbums() async throws {
    let paths = RequestPaths()
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        await paths.append(request.url!.path)
        return response(request, json: request.url!.path.hasSuffix("/server/ping") ? #"{"res":"pong"}"# : "[]")
    }
    try await client.testConnection()
    #expect(await paths.all() == ["/api/server/ping", "/api/albums"])
}

@Test func badPingDoesNotSendAPIKey() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "secret")) { request in
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
        return response(request, json: #"{"res":"nope"}"#)
    }
    await #expect(throws: ImmichError.badResponse) { try await client.testConnection() }
}

@Test func imageDataUsesImmichAssetPaths() async throws {
    let paths = RequestPaths()
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        await paths.append(components.path + (components.query.map { "?\($0)" } ?? ""))
        return response(request)
    }
    _ = try await client.imageData(assetID: "ID", size: .thumbnail)
    _ = try await client.imageData(assetID: "ID", size: .preview)
    _ = try await client.imageData(assetID: "ID", size: .original)
    #expect(await paths.all() == ["/api/assets/ID/thumbnail?size=thumbnail", "/api/assets/ID/thumbnail?size=preview", "/api/assets/ID/original"])
}

@Test func basePathsIPv6AndUppercaseSchemeAreHandled() async throws {
    #expect(try ImmichClient.normalizedURL("HTTPS://Immich.example").absoluteString == "https://Immich.example")
    #expect(try ImmichClient.normalizedURL("http://[fd7a::1]:2283").absoluteString == "http://[fd7a::1]:2283")
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "https://immich.example/base")!, apiKey: "k")) { request in
        #expect(request.url!.path == "/base/api/albums")
        return response(request)
    }
    _ = try await client.albums()
}

@Test func albumsDecodeNullAndStringCovers() async throws {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        response(request, json: #"[{"id":"a","albumName":"Null","assetCount":0,"albumThumbnailAssetId":null},{"id":"b","albumName":"Cover","assetCount":1,"albumThumbnailAssetId":"asset"}]"#)
    }
    let albums = try await client.albums()
    #expect(albums.map(\.coverAssetID) == [nil, "asset"])
}

@Test func serverStatus500IsPreserved() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in response(request, status: 500) }
    await #expect(throws: ImmichError.server(status: 500)) { try await client.albums() }
}

@Test func parsesStandardLocalDateTime() async throws {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        response(request, json: #"{"assets":{"items":[{"id":"a","localDateTime":"2024-01-02T03:04:05Z"}],"nextCursor":null}}"#)
    }
    let photos = try await client.photos(inAlbums: ["album"])
    #expect(photos[0].capturedAt?.timeIntervalSince1970 == 1704164645)
}

@Test func numericNextCursorIsBadResponse() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        response(request, json: #"{"assets":{"items":[],"nextCursor":7}}"#)
    }
    await #expect(throws: ImmichError.badResponse) { try await client.photos(inAlbums: ["album"]) }
}

@Test func secureConnectionFailureIsBadResponse() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in
        throw URLError(.secureConnectionFailed)
    }
    await #expect(throws: ImmichError.badResponse) { try await client.albums() }
}

@Test func searchesPagesAndDeduplicatesPhotos() async throws {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        #expect(request.httpMethod == "POST")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["size"] as? Int == 1000)
        #expect(body["withExif"] as? Bool == true)
        #expect((body["filter"] as! [String: Any])["type"] != nil)
        if body["cursor"] == nil {
            #expect(request.url!.path == "/api/search/metadata")
            #expect(String(data: request.httpBody!, encoding: .utf8)!.contains("album-1"))
            return response(request, json: #"{"assets":{"items":[{"id":"a","width":120,"height":200,"localDateTime":"2024-01-02T03:04:05.123Z"}],"nextCursor":"next"}}"#)
        }
        #expect(body["cursor"] as? String == "next")
        return response(request, json: #"{"assets":{"items":[{"id":"a","width":120,"height":200},{"id":"b","width":null,"height":null,"localDateTime":"invalid"}],"nextCursor":null}}"#)
    }
    let photos = try await client.photos(inAlbums: ["album-1"])
    #expect(photos.map(\.id) == ["a", "b"])
    #expect(photos[0].capturedAt != nil)
    #expect(photos[1].width == nil && photos[1].capturedAt == nil)
}

private struct UnknownFailure: Error {}

@Test func nonHTTPResponseIsBadResponse() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        (Data("[]".utf8), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 2, textEncodingName: nil))
    }
    await #expect(throws: ImmichError.badResponse) { try await client.albums() }
}

@Test func unknownFetchErrorIsBadResponse() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in throw UnknownFailure() }
    await #expect(throws: ImmichError.badResponse) { try await client.albums() }
}

@Test func emptyNextCursorEndsPaging() async throws {
    let paths = RequestPaths()
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        await paths.append(request.url!.path)
        return response(request, json: #"{"assets":{"items":[{"id":"a"}],"nextCursor":""}}"#)
    }
    let photos = try await client.photos(inAlbums: ["album"])
    #expect(photos.map(\.id) == ["a"])
    #expect(await paths.all().count == 1)
}

@Test func malformedAlbumRowIsBadResponse() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        response(request, json: #"[{"id":"a","albumName":"NoCover","assetCount":1}]"#)
    }
    await #expect(throws: ImmichError.badResponse) { try await client.albums() }
}

@Test func unsafeAssetIDsAreRejectedBeforeAnyRequest() async {
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in
        Issue.record("unexpected request")
        throw ImmichError.badResponse
    }
    for id in ["", "../x", "a?b", "a#b"] {
        await #expect(throws: ImmichError.badResponse) { try await client.imageData(assetID: id, size: .preview) }
    }
}

@Test func pagingStopsAfterThousandPages() async {
    let paths = RequestPaths()
    let client = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        await paths.append(request.url!.path)
        let n = await paths.all().count
        return response(request, json: #"{"assets":{"items":[],"nextCursor":"c\#(n)"}}"#)
    }
    await #expect(throws: ImmichError.badResponse) { try await client.photos(inAlbums: ["album"]) }
    #expect(await paths.all().count == 1000)
}

@Test func emptyAlbumsDoNotFetchAndRepeatedCursorFails() async throws {
    let empty = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { _ in Issue.record("unexpected request"); throw ImmichError.badResponse }
    #expect(try await empty.photos(inAlbums: []).isEmpty)
    let repeating = ImmichClient(config: ServerConfig(baseURL: URL(string: "http://server")!, apiKey: "k")) { request in
        response(request, json: #"{"assets":{"items":[],"nextCursor":"same"}}"#)
    }
    do {
        _ = try await repeating.photos(inAlbums: ["a"])
        Issue.record("Expected repeated cursor error")
    } catch let error as ImmichError {
        #expect(error == .badResponse)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}
