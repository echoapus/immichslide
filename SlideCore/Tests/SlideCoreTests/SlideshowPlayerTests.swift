import Foundation
import Testing
@testable import SlideCore

/// In-memory server. Errors can be set and cleared while a test runs. Requests can be held: a held request
/// suspends until `release` and ignores cancellation, like a slow network.
actor FakeSource: PhotoSource {
    private let library: [Photo]
    private var listError: ImmichError?
    private var assetErrors: [String: ImmichError] = [:]
    private var held: Set<String> = []
    private var parked: [String: [CheckedContinuation<Data, Error>]] = [:]
    private var inFlight = 0
    private(set) var peakInFlight = 0
    private(set) var requestCount = 0
    /// Asset IDs in the order they were requested.
    private(set) var requested: [String] = []

    init(photos: [Photo]) {
        self.library = photos
    }

    func setListError(_ error: ImmichError?) { listError = error }
    func setAssetError(_ id: String, _ error: ImmichError?) { assetErrors[id] = error }
    func hold(_ id: String) { held.insert(id) }
    func isParked(_ id: String) -> Bool { !(parked[id]?.isEmpty ?? true) }

    /// Finishes the held requests for `id`: with `error`, or with the asset's data.
    func release(_ id: String, error: ImmichError? = nil) {
        held.remove(id)
        for waiter in parked.removeValue(forKey: id) ?? [] {
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume(returning: Data(id.utf8))
            }
        }
    }

    func testConnection() async throws {}
    func albums() async throws -> [Album] { [] }

    func photos(inAlbums albumIDs: [String]) async throws -> [Photo] {
        if let listError { throw listError }
        return library
    }

    func imageData(assetID: String, size: ImageSize) async throws -> Data {
        requestCount += 1
        requested.append(assetID)
        inFlight += 1
        peakInFlight = max(peakInFlight, inFlight)
        defer { inFlight -= 1 }
        if held.contains(assetID) {
            return try await withCheckedThrowingContinuation { parked[assetID, default: []].append($0) }
        }
        if let error = assetErrors[assetID] { throw error }
        return Data(assetID.utf8)
    }
}

/// Decoder that suspends every decode until the test releases it; records the peak of overlapping decodes.
actor DecodeGate {
    private var inFlight = 0
    private(set) var peak = 0
    private var parked: [(Data, CheckedContinuation<String, Never>)] = []
    private var isOpen = false

    var suspended: Int { parked.count }

    func decode(_ data: Data) async -> String {
        inFlight += 1
        peak = max(peak, inFlight)
        defer { inFlight -= 1 }
        if isOpen { return String(decoding: data, as: UTF8.self) }
        return await withCheckedContinuation { parked.append((data, $0)) }
    }

    /// Lets the oldest suspended decode finish.
    func releaseNext() {
        guard !parked.isEmpty else { return }
        let (data, continuation) = parked.removeFirst()
        continuation.resume(returning: String(decoding: data, as: UTF8.self))
    }

    /// Lets every decode finish, now and later, so nothing stays suspended when a test ends.
    func open() {
        isOpen = true
        for (data, continuation) in parked {
            continuation.resume(returning: String(decoding: data, as: UTF8.self))
        }
        parked = []
    }
}

/// Counts live picture objects.
final class Tracker: @unchecked Sendable {
    private let lock = NSLock()
    private var live = 0
    private var peak = 0

    func add() {
        lock.lock(); live += 1; peak = max(peak, live); lock.unlock()
    }

    func remove() {
        lock.lock(); live -= 1; lock.unlock()
    }

    var liveCount: Int { lock.lock(); defer { lock.unlock() }; return live }
    var peakCount: Int { lock.lock(); defer { lock.unlock() }; return peak }
}

final class Tracked: Sendable {
    private let tracker: Tracker

    init(_ tracker: Tracker) {
        self.tracker = tracker
        tracker.add()
    }

    deinit { tracker.remove() }
}

private func photo(_ id: String, portrait: Bool = false) -> Photo {
    Photo(id: id, width: portrait ? 1 : 2, height: portrait ? 2 : 1, capturedAt: nil)
}

private func settings(order: PlaybackOrder = .sequential, portrait: PortraitMode = .single,
                      interval: Int = 3600) -> SlideshowSettings {
    var s = SlideshowSettings()
    s.order = order
    s.portraitMode = portrait
    s.intervalSeconds = interval
    return s
}

@MainActor
private func makePlayer(_ source: FakeSource, order: PlaybackOrder = .sequential,
                        portrait: PortraitMode = .single, interval: Int = 3600,
                        retry: Duration = .milliseconds(5),
                        decode: (@Sendable (Data) async throws -> String)? = nil) -> SlideshowPlayer<String> {
    // The default interval is long: no automatic advance during these tests.
    SlideshowPlayer<String>(source: source, albumIDs: ["album"],
                            settings: settings(order: order, portrait: portrait, interval: interval),
                            retryDelay: retry,
                            decode: decode ?? { String(decoding: $0, as: UTF8.self) })
}

/// Polls until the condition holds or about two seconds pass.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// Polls until a request for `id` is held, or about two seconds pass.
private func awaitParked(_ source: FakeSource, _ id: String) async -> Bool {
    for _ in 0..<400 {
        if await source.isParked(id) { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

/// Polls until a request for `id` has been made, or about two seconds pass.
private func awaitRequested(_ source: FakeSource, _ id: String) async -> Bool {
    for _ in 0..<400 {
        if await source.requested.contains(id) { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

/// Polls until at least `count` decodes are suspended in the gate, or about two seconds pass.
private func awaitSuspended(_ gate: DecodeGate, _ count: Int) async -> Bool {
    for _ in 0..<400 {
        if await gate.suspended >= count { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

@MainActor @Test func firstFrameAppears() async {
    let a = photo("a")
    let source = FakeSource(photos: [a, photo("b")])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(player.frame?.pictures == ["a"])
    player.stop()
}

@MainActor @Test func manualNavigationWhilePaused() async {
    let a = photo("a"), b = photo("b")
    let player = makePlayer(FakeSource(photos: [a, b]))
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })

    player.togglePause()
    #expect(player.isPaused)
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.previous()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(player.isPaused)
    player.stop()
}

@MainActor @Test func offlineThenRecovers() async {
    let a = photo("a")
    let source = FakeSource(photos: [a])
    await source.setAssetError("a", .hostUnreachable)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.isOffline })
    #expect(player.frame == nil)

    await source.setAssetError("a", nil)
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(!player.isOffline)
    player.stop()
}

@MainActor @Test func badPhotoIsSkipped() async {
    let good = photo("good")
    let source = FakeSource(photos: [photo("bad"), good])
    await source.setAssetError("bad", .badResponse)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(good) })
    player.stop()
}

@MainActor @Test func unauthorizedSetsFailure() async {
    let source = FakeSource(photos: [photo("a")])
    await source.setListError(.unauthorized)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.failure == .unauthorized })
    #expect(player.frame == nil)
    player.stop()
}

@MainActor @Test func emptyAlbumIsEmpty() async {
    let player = makePlayer(FakeSource(photos: []))
    player.start()
    #expect(await eventually { player.isEmpty })
    #expect(player.frame == nil)
    #expect(player.failure == nil)
    player.stop()
}

@MainActor @Test func preloadFailureFollowedByPrevious() async {
    // c is a bad photo: its preload is skipped, so the preload after b is d.
    let a = photo("a"), b = photo("b"), c = photo("c"), d = photo("d")
    let source = FakeSource(photos: [a, b, c, d])
    await source.setAssetError("c", .badResponse)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })

    player.previous()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(d) })
    player.stop()
}

@MainActor @Test func pauseAndResumeDuringSlowPrevious() async {
    // Three photos: after b the preload is c, so a is really requested again by previous.
    let a = photo("a"), b = photo("b"), c = photo("c")
    let source = FakeSource(photos: [a, b, c])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })

    await source.hold("a")
    player.previous()
    #expect(await awaitParked(source, "a"))
    player.togglePause()
    #expect(player.isPaused)
    await source.release("a")
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(player.isPaused)

    player.togglePause()
    #expect(!player.isPaused)
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.stop()
}

@MainActor @Test func rapidNextCallsDecodeOneAtATime() async {
    let photos = ["a", "b", "c", "d", "e", "f", "g"].map { photo($0) }
    let source = FakeSource(photos: photos)
    let gate = DecodeGate()
    let player = makePlayer(source, decode: { await gate.decode($0) })
    player.start()
    #expect(await awaitSuspended(gate, 1))  // decode of a
    await gate.releaseNext()
    #expect(await awaitSuspended(gate, 1))  // preload of b is decoding

    for _ in 0..<5 { player.next() }
    await gate.releaseNext()  // the preload finishes; the five presses then load one position
    #expect(await awaitSuspended(gate, 1))  // decode of f
    #expect(await gate.peak == 1)
    await gate.releaseNext()
    #expect(await eventually { player.frame?.slide == .single(photos[5]) })
    #expect(await gate.peak == 1)
    #expect(await source.peakInFlight == 1)
    player.stop()
    await gate.open()
}

@MainActor @Test func pauseResumeAfterSkippedPreloadKeepsRequestsAndPicturesBounded() async {
    let photos = ["a", "b", "c", "d", "e", "f", "g", "h"].map { photo($0, portrait: true) }
    let source = FakeSource(photos: photos)
    await source.setAssetError("c", .badResponse)
    await source.setAssetError("d", .badResponse)
    let tracker = Tracker()
    let player = SlideshowPlayer<Tracked>(source: source, albumIDs: ["album"],
                                          settings: settings(portrait: .collage), retryDelay: .milliseconds(5),
                                          decode: { _ in Tracked(tracker) })
    player.start()
    #expect(await eventually { player.frame?.slide == .pair(photos[0], photos[1]) })
    // The preload skips c+d and loads e+f.
    #expect(await eventually { tracker.liveCount == 4 })
    await settle()
    player.togglePause()
    player.togglePause()
    try? await Task.sleep(for: .milliseconds(50))
    let log = await source.requested
    #expect(Set(log).count == log.count)
    #expect(tracker.peakCount <= 4)
    player.stop()
}

@MainActor @Test func nextAfterOfflinePreloadUsesCachedSlide() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let source = FakeSource(photos: [a, b, c])
    await source.setAssetError("b", .badResponse)  // the preload skips b and caches c
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(await awaitRequested(source, "c"))
    await settle()

    await source.setAssetError("b", .hostUnreachable)  // the server goes away
    player.next()
    #expect(await eventually { player.frame?.slide == .single(c) })
    #expect(await source.requested.filter { $0 == "b" }.count == 1)
    player.stop()
}

@MainActor @Test func layoutBookkeepingFollowsCommittedQueue() async {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true), l = photo("l")
    let source = FakeSource(photos: [p1, p2, l])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p1) })
    player.togglePause()
    player.apply(settings(portrait: .collage))
    #expect(await eventually { player.frame?.slide == .pair(p1, p2) })

    await source.hold("l")
    player.next()
    #expect(await awaitParked(source, "l"))
    // A settings change that does not touch the layout must not cancel the pending navigation.
    var changed = settings(portrait: .collage)
    changed.showsDate = true
    player.apply(changed)
    await source.release("l")
    #expect(await eventually { player.frame?.slide == .single(l) })
    player.stop()
}

@MainActor @Test func collageRetryKeepsFailedPartner() async {
    let ids = ["a", "b", "c", "d"]
    let photos = ids.map { photo($0, portrait: true) }
    for _ in 0..<30 {
        let source = FakeSource(photos: photos)
        let player = makePlayer(source, order: .shuffled)
        player.start()
        #expect(await eventually { player.frame != nil })
        guard case .single(let first) = player.frame?.slide else { Issue.record("expected a single"); return }
        // Every other photo is forbidden: the collage's partner fails.
        for id in ids where id != first.id { await source.setAssetError(id, .forbidden) }
        let collage = settings(order: .shuffled, portrait: .collage)
        player.apply(collage)
        #expect(await eventually { player.failure == .forbidden })
        let partnerID = await source.requested.last ?? ""
        let partner = photos.first { $0.id == partnerID }!

        for id in ids { await source.setAssetError(id, nil) }
        player.apply(collage)
        #expect(await eventually { player.frame?.slide == .pair(first, partner) })
        player.stop()
    }
}

@MainActor @Test func cancelledRequestReturningForbiddenIsIgnored() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let source = FakeSource(photos: [a, b, c])
    await source.hold("b")
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(await awaitParked(source, "b"))
    player.togglePause()

    player.next()
    player.next()
    await source.release("b", error: .forbidden)
    #expect(await eventually { player.frame?.slide == .single(c) })
    #expect(player.failure == nil)
    player.stop()
}

@MainActor @Test func collageOnWhilePausedWithNavigationPendingLosesNoPhoto() async {
    let p1 = photo("p1", portrait: true), l1 = photo("l1"), p2 = photo("p2", portrait: true), l2 = photo("l2")
    let source = FakeSource(photos: [p1, l1, p2, l2])
    await source.hold("l1")
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p1) })
    #expect(await awaitParked(source, "l1"))
    player.togglePause()

    player.next()
    player.apply(settings(portrait: .collage))
    await source.release("l1")
    #expect(await eventually { player.frame?.slide == .pair(p1, p2) })

    player.next()
    #expect(await eventually { player.frame?.slide == .single(l1) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(l2) })
    player.stop()
}

@MainActor @Test func singleAndCollageOnCurrentPortraitWhilePaused() async {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true)
    let source = FakeSource(photos: [p1, p2])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p1) })
    player.togglePause()

    let collage = settings(portrait: .collage)
    player.apply(collage)
    #expect(await eventually { player.frame?.slide == .pair(p1, p2) })

    player.apply(settings(portrait: .single))
    #expect(await eventually { player.frame?.slide == .single(p1) })
    player.previous()
    #expect(await eventually { player.frame?.slide == .single(p2) })
    player.stop()
}

@MainActor @Test func goBackThenApplyKeepsPhotosInOrder() async {
    let a = photo("a"), b = photo("b"), c = photo("c"), d = photo("d")
    let player = makePlayer(FakeSource(photos: [a, b, c, d]))
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.togglePause()
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(c) })
    player.previous()
    #expect(await eventually { player.frame?.slide == .single(b) })

    player.apply(settings(order: .shuffled))
    player.next()
    #expect(await eventually { player.frame?.slide == .single(d) })
    player.stop()
}

@MainActor @Test func oneFailingPhotoOfPairShowsTheOther() async {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true), l1 = photo("l1")
    let source = FakeSource(photos: [p1, p2, l1])
    await source.setAssetError("p2", .badResponse)
    let player = makePlayer(source, portrait: .collage)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p1) })
    #expect(player.frame?.pictures == ["p1"])
    player.next()
    #expect(await eventually { player.frame?.slide == .single(l1) })
    player.stop()
}

@MainActor @Test func stopThenNextAndApplyDoNothing() async {
    let a = photo("a"), b = photo("b")
    let source = FakeSource(photos: [a, b])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.stop()
    let requests = await source.requestCount

    player.next()
    player.previous()
    player.togglePause()
    player.togglePause()
    player.apply(settings(order: .shuffled))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(player.frame?.slide == .single(a))
    #expect(await source.requestCount == requests)
}

@MainActor @Test func startAfterFailureAndStopClearsIt() async {
    let a = photo("a")
    let source = FakeSource(photos: [a])
    await source.setListError(.unauthorized)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.failure == .unauthorized })
    player.stop()

    await source.setListError(nil)
    player.start()
    #expect(player.failure == nil)
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.stop()
}

@MainActor @Test func pausingDuringOfflinePreloadClearsOffline() async {
    let a = photo("a"), b = photo("b")
    let source = FakeSource(photos: [a, b])
    await source.setAssetError("b", .hostUnreachable)  // the preload of b retries
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(await eventually { player.isOffline })
    player.togglePause()
    #expect(!player.isOffline)

    await source.setAssetError("b", nil)
    player.togglePause()
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.stop()
}

@MainActor @Test func failureAfterFrameRecoversOnSameSettingsApply() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let source = FakeSource(photos: [a, b, c])
    await source.setAssetError("b", .unauthorized)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    #expect(await eventually { player.failure == .unauthorized })
    #expect(player.frame?.slide == .single(a))

    await source.setAssetError("b", nil)
    let before = await source.requestCount
    player.apply(settings())
    #expect(player.failure == nil)
    // The retry must happen by itself: a new request before any navigation command.
    #expect(await eventually { player.frame?.slide == .single(b) })
    #expect(await source.requestCount > before)
    player.next()
    #expect(await eventually { player.frame?.slide == .single(c) })
    player.stop()
}

@MainActor @Test func automaticTransitionWithZeroInterval() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let player = makePlayer(FakeSource(photos: [a, b, c]), interval: 0)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(b) })
    #expect(await eventually { player.frame?.slide == .single(c) })
    player.stop()
}

@MainActor @Test func playerIsFreedAfterStop() async {
    weak var weakPlayer: SlideshowPlayer<String>?
    do {
        let player = makePlayer(FakeSource(photos: [photo("a"), photo("b")]))
        weakPlayer = player
        player.start()
        #expect(await eventually { player.frame != nil })
        player.stop()
    }
    #expect(await eventually { weakPlayer == nil })
}

/// Lets queued work on the main actor run a few times.
private func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

@MainActor @Test func stoppedSessionFreezesFrame() async {
    let source = FakeSource(photos: [photo("a"), photo("b"), photo("c")])
    let player = makePlayer(source, interval: 0)
    for _ in 0..<40 {
        player.start()
        #expect(await eventually { player.frame != nil })
        player.stop()
        let frozen = player.frame?.id
        try? await Task.sleep(for: .milliseconds(20))
        #expect(player.frame?.id == frozen)
    }
}

@MainActor @Test func pauseRightAfterNextStillShowsNextSlide() async {
    let a = photo("a"), b = photo("b")
    let player = makePlayer(FakeSource(photos: [a, b, photo("c")]))
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    player.togglePause()
    #expect(player.isPaused)
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.stop()
}

@MainActor @Test func resumeRightAfterNextWhilePausedKeepsNavigation() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let player = makePlayer(FakeSource(photos: [a, b, c]))
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.togglePause()
    player.next()
    player.togglePause()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(c) })
    player.stop()
}

@MainActor @Test func offlineNavigationStillLoadsWhilePaused() async {
    let a = photo("a"), b = photo("b"), c = photo("c")
    let source = FakeSource(photos: [a, b, c])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })

    await source.setAssetError("a", .hostUnreachable)
    player.previous()
    #expect(await eventually { player.isOffline })
    player.togglePause()
    #expect(player.isPaused)
    #expect(player.isOffline)

    await source.setAssetError("a", nil)
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(player.isPaused)
    // Nothing else starts: no preloads or further requests while paused.
    let requests = await source.requestCount
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await source.requestCount == requests)
    #expect(player.frame?.slide == .single(a))
    player.stop()
}

@MainActor @Test func collageRetryAfterForbiddenPartnerAppliesLayout() async {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true)
    let source = FakeSource(photos: [p1, p2])
    await source.setAssetError("p2", .forbidden)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p1) })

    player.apply(settings(portrait: .collage))
    #expect(await eventually { player.failure == .forbidden })
    #expect(player.frame?.slide == .single(p1))

    await source.setAssetError("p2", nil)
    player.apply(settings(portrait: .collage))
    #expect(await eventually { player.frame?.slide == .pair(p1, p2) })
    player.stop()
}

@MainActor @Test func previousAfterPrefetchKeepsQueuePosition() async {
    // Shuffled three-photo passes: the preload of the next pass can start with the photo previous goes to.
    let photos = ["a", "b", "c"].map { photo($0) }
    for _ in 0..<30 {
        let player = makePlayer(FakeSource(photos: photos), order: .shuffled)
        player.start()
        #expect(await eventually { player.frame?.id == 1 })
        player.next()
        #expect(await eventually { player.frame?.id == 2 })
        player.next()
        #expect(await eventually { player.frame?.id == 3 })
        await settle()
        let last = player.frame?.slide
        player.previous()
        #expect(await eventually { player.frame?.id == 4 })
        await settle()
        player.next()
        #expect(await eventually { player.frame?.slide == last })
        player.stop()
    }
}

@MainActor @Test func splittingPairKeepsVisiblePhoto() async {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true), l = photo("l")
    let source = FakeSource(photos: [p1, p2, l])
    await source.setAssetError("p1", .badResponse)
    let player = makePlayer(source, portrait: .collage)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(p2) })

    player.apply(settings(portrait: .single))
    #expect(await eventually { player.frame?.slide == .single(p2) })
    player.next()
    #expect(await eventually { player.frame?.slide == .single(l) })
    player.stop()
}

@MainActor @Test func manualBackwardNavigationStaysWithinPictureBudget() async {
    let photos = ["a", "b", "c", "d", "e", "f"].map { photo($0, portrait: true) }
    let tracker = Tracker()
    let player = SlideshowPlayer<Tracked>(source: FakeSource(photos: photos), albumIDs: ["album"],
                                          settings: settings(portrait: .collage), retryDelay: .milliseconds(5),
                                          decode: { _ in Tracked(tracker) })
    player.start()
    #expect(await eventually { player.frame?.slide == .pair(photos[0], photos[1]) })
    player.next()
    #expect(await eventually { player.frame?.slide == .pair(photos[2], photos[3]) })
    await settle()  // the preload of e and f is in place
    player.previous()
    #expect(await eventually { player.frame?.slide == .pair(photos[0], photos[1]) })
    await settle()
    // Current pair, the destination, and at most the next preload.
    #expect(tracker.peakCount <= 4)
    player.stop()
}

@MainActor @Test func stopClearsOfflineState() async {
    let source = FakeSource(photos: [photo("a")])
    await source.setAssetError("a", .hostUnreachable)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.isOffline })
    player.stop()
    #expect(!player.isOffline)
}

@MainActor @Test func offlineThenNotFoundClearsOfflineState() async {
    let source = FakeSource(photos: [photo("a")])
    await source.setAssetError("a", .hostUnreachable)
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.isOffline })
    // The server answers again, but every asset is missing: the outage is over.
    await source.setAssetError("a", .server(status: 404))
    #expect(await eventually { !player.isOffline })
    #expect(player.frame == nil)
    player.stop()
}

@MainActor @Test func pausingBeforeFirstFrameStillShowsIt() async {
    let a = photo("a")
    let player = makePlayer(FakeSource(photos: [a, photo("b")]))
    player.start()
    player.togglePause()
    #expect(await eventually { player.frame?.slide == .single(a) })
    #expect(player.isPaused)
    player.stop()
}

@MainActor @Test func shuffledPassesWithCorruptPhotoNeverRepeatAndShowEveryLoadablePhoto() async {
    // Three loadable photos and one corrupt one: every pass shows the three, in three frames.
    let good = ["a", "b", "c"]
    let source = FakeSource(photos: (good + ["bad"]).map { photo($0) })
    await source.setAssetError("bad", .badResponse)
    let player = makePlayer(source, order: .shuffled)
    player.start()
    #expect(await eventually { player.frame != nil })
    var ids = [player.frame!.slide.photos[0].id]
    for step in 1..<60 {
        player.next()
        #expect(await eventually { player.frame?.id == step + 1 })
        ids.append(player.frame!.slide.photos[0].id)
    }
    #expect(zip(ids, ids.dropFirst()).allSatisfy { $0 != $1 })
    for pass in 0..<(ids.count / 3) {
        #expect(Set(ids[(pass * 3)..<(pass * 3 + 3)]) == Set(good))
    }
    player.stop()
}

@MainActor @Test func allBadPhotosStayPaced() async {
    let source = FakeSource(photos: [photo("a"), photo("b")])
    await source.setAssetError("a", .badResponse)
    await source.setAssetError("b", .badResponse)
    let player = makePlayer(source, retry: .milliseconds(50))
    let clock = ContinuousClock()
    let began = clock.now
    player.start()
    for _ in 0..<400 where await source.requestCount < 5 {
        try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(await source.requestCount >= 5)
    // Five attempts in a row: the last three each wait a retry delay.
    #expect(began.duration(to: clock.now) >= .milliseconds(120))
    player.stop()
}

@MainActor @Test func shuffledCorruptPhotosNeverWaitWhileUntriedPhotoRemains() async {
    // Four corrupt photos can fail in a row across a pass boundary; two good ones keep the retry delay unused.
    let good = ["a", "b"], bad = ["c", "d", "e", "f"]
    let source = FakeSource(photos: (good + bad).map { photo($0) })
    for id in bad { await source.setAssetError(id, .badResponse) }
    let player = makePlayer(source, order: .shuffled, retry: .seconds(3))
    player.start()
    #expect(await eventually { player.frame != nil })
    for step in 1...60 {
        player.next()
        #expect(await eventually { player.frame?.id == step + 1 })
    }
    player.stop()
}

@MainActor @Test func undoingFailedLayoutChangeWhilePausedClearsFailure() async {
    let a = photo("a", portrait: true), b = photo("b", portrait: true)
    let source = FakeSource(photos: [a, b])
    let player = makePlayer(source)
    player.start()
    #expect(await eventually { player.frame?.slide == .single(a) })
    player.togglePause()
    await source.setAssetError("b", .forbidden)
    player.apply(settings(portrait: .collage))
    #expect(await eventually { player.failure == .forbidden })

    player.apply(settings())
    #expect(player.failure == nil)
    #expect(player.frame?.slide == .single(a))
    await source.setAssetError("b", nil)
    player.next()
    #expect(await eventually { player.frame?.slide == .single(b) })
    player.stop()
}
