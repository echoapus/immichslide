import Foundation
import Observation

/// Drives one slideshow with a single cancellable Task at a time. Each new task waits for the previous one to finish,
/// so at most one load runs. `queue` is the committed position and always matches the frame on screen.
@MainActor @Observable
public final class SlideshowPlayer<Picture: Sendable> {
    public struct Frame {
        public let id: Int
        public let slide: Slide
        public let pictures: [Picture]
    }

    public private(set) var frame: Frame?
    public private(set) var isPaused = false
    public private(set) var isOffline = false
    public private(set) var failure: ImmichError?
    public private(set) var isEmpty = false

    /// A slide whose pictures are loaded, with the queue positioned on it.
    private struct Loaded {
        let queue: SlideQueue
        let slide: Slide
        let pictures: [Picture]
    }

    @ObservationIgnored private let source: any PhotoSource
    @ObservationIgnored private let albumIDs: [String]
    @ObservationIgnored private var settings: SlideshowSettings
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let decode: @Sendable (Data) async throws -> Picture
    @ObservationIgnored private var queue: SlideQueue?
    /// Requested position of a pending navigation, and its direction.
    @ObservationIgnored private var target: SlideQueue?
    @ObservationIgnored private var targetBack = false
    @ObservationIgnored private var prefetched: Loaded?
    @ObservationIgnored private var photoCount = 0
    /// Distinct photos that failed since the last successful decode.
    @ObservationIgnored private var failedIDs = Set<String>()
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var started = false

    /// Work that must run before playback can be considered idle.
    private var pending: Bool { frame == nil || target != nil }
    /// Ids of the photos on screen, passed to every forward advance.
    private var visibleIDs: Set<String> { Set(frame?.slide.photos.map(\.id) ?? []) }

    public init(source: any PhotoSource, albumIDs: [String], settings: SlideshowSettings,
                retryDelay: Duration = .seconds(5), decode: @escaping @Sendable (Data) async throws -> Picture) {
        self.source = source
        self.albumIDs = albumIDs
        self.settings = settings
        self.retryDelay = retryDelay
        self.decode = decode
    }

    public func start() {
        guard !started else { return }
        started = true
        frame = nil
        queue = nil
        target = nil
        prefetched = nil
        failure = nil
        isPaused = false
        isOffline = false
        isEmpty = false
        failedIDs = []
        launch { try await $0.run() }
    }

    public func stop() {
        task?.cancel()
        started = false
        target = nil
        prefetched = nil
        isOffline = false
    }

    public func togglePause() {
        isPaused.toggle()
        guard started else { return }
        if isPaused {
            // Pending work keeps going (even when offline) and run() stops by itself once it has loaded.
            guard !pending else { return }
            task?.cancel()
            isOffline = false
        } else if !pending || failure != nil {
            launch { try await $0.run() }
        }
    }

    public func next() {
        move(back: false)
    }

    public func previous() {
        move(back: true)
    }

    public func apply(_ new: SlideshowSettings) {
        let old = settings
        settings = new
        guard started else { return }
        let hadFailure = failure != nil
        if old.quality != new.quality { prefetched = nil }
        if frame == nil {
            // No frame yet: apply to the queue and restart the first load, if there is a queue or a failure to retry.
            if queue != nil { queue?.apply(new) }
            if hadFailure || queue != nil { launch { try await $0.run() } }
            return
        }
        if hadFailure, target != nil, new == old {
            // Retry the failed target as it was requested; rebuilding would pick a different partner.
            launch { try await $0.run() }
            return
        }
        let layoutChanged = new.order != old.order || new.portraitMode != old.portraitMode
            || new.order != queue?.settings.order || new.portraitMode != queue?.settings.portraitMode
        if layoutChanged, var rebuilt = queue {
            rebuilt.apply(new, visible: frame?.slide.photos.first?.id)
            prefetched = nil
            if rebuilt.current != queue?.current {
                target = rebuilt
                targetBack = false
            } else {
                queue = rebuilt
                target = nil
            }
            if target != nil || !isPaused {
                launch { try await $0.run() }
            } else {
                task?.cancel()
                isOffline = false
                failure = nil
            }
            return
        }
        if hadFailure {
            if target != nil || !isPaused { launch { try await $0.run() } }
        } else if old.intervalSeconds != new.intervalSeconds || old.quality != new.quality,
                  target == nil, !isPaused {
            launch { try await $0.run() }
        }
    }

    /// Cancels the running task and starts `body` after it has finished. The task holds the player weakly.
    private func launch(_ body: @escaping @MainActor (SlideshowPlayer<Picture>) async throws -> Void) {
        let previous = task
        previous?.cancel()
        failure = nil
        task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                try await body(self)
            } catch let error as ImmichError {
                if !Task.isCancelled {
                    self.failure = error
                    self.isOffline = false
                }
            } catch {
                // Cancelled: a newer task has taken over.
            }
        }
    }

    /// The only body ever launched: loads what is missing, then plays unless paused.
    private func run() async throws {
        if queue == nil {
            guard try await loadPhotos() else { return }
        }
        if frame == nil { try await showFirst() }
        if target != nil { try await loadTarget(back: targetBack) }
        if !isPaused { try await play() }
    }

    /// Moves the requested position one slide now, so quick presses add up; the load follows the latest request.
    private func move(back: Bool) {
        guard started, frame != nil, var position = target ?? queue else { return }
        if back {
            let before = position.current
            position.goBack()
            // At the start of a pass with nothing pending, previous does nothing.
            if target == nil && position.current == before { return }
        } else if target == nil, let loaded = prefetched {
            // The next playable slide is already loaded: go to it rather than past it.
            position = loaded.queue
        } else {
            position.advance(avoiding: visibleIDs)
        }
        target = position
        targetBack = back
        launch { try await $0.run() }
    }

    private func play() async throws {
        let clock = ContinuousClock()
        while true {
            // The interval counts from when the frame appeared.
            let deadline = clock.now.advanced(by: .seconds(settings.intervalSeconds))
            let next = try await prefetchNext()
            try await clock.sleep(until: deadline)
            try Task.checkCancellation()
            commit(next)
        }
    }

    /// Returns false when the album holds no photos.
    private func loadPhotos() async throws -> Bool {
        var photos: [Photo] = []
        while true {
            do {
                photos = try await source.photos(inAlbums: albumIDs)
                try Task.checkCancellation()
                break
            } catch let error as ImmichError where Self.isTransient(error) {
                try Task.checkCancellation()
                isOffline = true
                try await Task.sleep(for: retryDelay)
            }
        }
        isOffline = false
        isEmpty = photos.isEmpty
        guard !photos.isEmpty else { return false }
        photoCount = photos.count
        queue = SlideQueue(photos: photos, settings: settings)
        return true
    }

    private func showFirst() async throws {
        guard var position = queue else { return }
        while let slide = position.current {
            let (shown, pictures) = try await loadPictures(of: slide)
            try Task.checkCancellation()
            if !pictures.isEmpty {
                commit(Loaded(queue: position, slide: shown, pictures: pictures))
                return
            }
            position.advance()
        }
    }

    /// Loads the requested position, skipping slides whose photos all fail, in the requested direction.
    private func loadTarget(back: Bool) async throws {
        guard var position = target else { return }
        while let wanted = position.current {
            if let loaded = prefetched, loaded.queue.current == wanted {
                // Same slide, but the requested queue position is the one that counts.
                commit(Loaded(queue: position, slide: loaded.slide, pictures: loaded.pictures))
                return
            }
            prefetched = nil
            let (shown, pictures) = try await loadPictures(of: wanted)
            try Task.checkCancellation()
            if !pictures.isEmpty {
                commit(Loaded(queue: position, slide: shown, pictures: pictures))
                return
            }
            let before = position.current
            if back {
                position.goBack()
                // Past the first slide: keep the present frame.
                if position.current == before { break }
            } else {
                position.advance(avoiding: visibleIDs)
            }
            target = position
        }
        target = nil
    }

    /// The slide after the committed one, loaded in the background. Failing slides are skipped.
    private func prefetchNext() async throws -> Loaded {
        // Cleared on every commit, quality or layout change, and before any target load, so it is still current.
        if let loaded = prefetched { return loaded }
        guard var position = queue else { preconditionFailure("queue is empty") }
        while true {
            position.advance(avoiding: visibleIDs)
            guard let slide = position.current else { preconditionFailure("queue is empty") }
            let (shown, pictures) = try await loadPictures(of: slide)
            try Task.checkCancellation()
            if !pictures.isEmpty {
                let loaded = Loaded(queue: position, slide: shown, pictures: pictures)
                prefetched = loaded
                return loaded
            }
        }
    }

    private func commit(_ loaded: Loaded) {
        queue = loaded.queue
        target = nil
        prefetched = nil
        frameCount += 1
        frame = Frame(id: frameCount, slide: loaded.slide, pictures: loaded.pictures)
    }

    /// Pictures that loaded, and the slide to show: a pair with one photo missing shows that photo alone.
    private func loadPictures(of slide: Slide) async throws -> (Slide, [Picture]) {
        let size: ImageSize = settings.quality == .original ? .original : .preview
        var photos: [Photo] = []
        var pictures: [Picture] = []
        for photo in slide.photos {
            if let picture = try await picture(for: photo, size: size) {
                photos.append(photo)
                pictures.append(picture)
            }
        }
        guard let first = photos.first else { return (slide, []) }
        return (photos.count == 2 ? .pair(first, photos[1]) : .single(first), pictures)
    }

    private func picture(for photo: Photo, size: ImageSize) async throws -> Picture? {
        while true {
            do {
                let data = try await source.imageData(assetID: photo.id, size: size)
                try Task.checkCancellation()
                isOffline = false
                let picture = try await decode(data)
                try Task.checkCancellation()
                failedIDs = []
                return picture
            } catch let error as ImmichError where error == .unauthorized || error == .forbidden {
                try Task.checkCancellation()
                isOffline = false
                throw error
            } catch let error as ImmichError where Self.isTransient(error) {
                try Task.checkCancellation()
                isOffline = true
                try await Task.sleep(for: retryDelay)
            } catch {
                try Task.checkCancellation()
                isOffline = false
                // A whole pass of bad photos would spin; pace the attempts instead.
                failedIDs.insert(photo.id)
                if failedIDs.count >= photoCount {
                    try await Task.sleep(for: retryDelay)
                }
                return nil
            }
        }
    }

    private static func isTransient(_ error: ImmichError) -> Bool {
        switch error {
        case .hostUnreachable: true
        case .server(let status): status >= 500
        default: false
        }
    }
}
