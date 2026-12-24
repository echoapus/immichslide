import Testing
@testable import SlideCore

private func photo(_ id: String, portrait: Bool = false) -> Photo {
    Photo(id: id, width: portrait ? 1 : 2, height: portrait ? 2 : 1, capturedAt: nil)
}

private func settings(order: PlaybackOrder = .sequential, portrait: PortraitMode = .single) -> SlideshowSettings {
    var s = SlideshowSettings()
    s.order = order
    s.portraitMode = portrait
    return s
}

/// Advances through one full pass (`count` slides after the current one) and returns the slides seen.
private func drain(_ queue: inout SlideQueue, _ count: Int) -> [Slide] {
    (0..<count).compactMap { _ in
        queue.advance()
        return queue.current
    }
}

@Test func sequentialWrapsAround() {
    let a = photo("a"), b = photo("b"), c = photo("c")
    var queue = SlideQueue(photos: [a, b, c], settings: settings())
    #expect(queue.current == .single(a))
    #expect(drain(&queue, 4) == [.single(b), .single(c), .single(a), .single(b)])
}

@Test func emptyLibraryHasNoSlides() {
    var queue = SlideQueue(photos: [], settings: settings())
    #expect(queue.current == nil)
    #expect(queue.upcoming == nil)
    queue.advance()
    #expect(queue.current == nil)
}

@Test func goBackStaysAtStartOfPass() {
    let a = photo("a"), b = photo("b")
    var queue = SlideQueue(photos: [a, b], settings: settings())
    queue.goBack()
    #expect(queue.current == .single(a))
    queue.advance()
    queue.goBack()
    #expect(queue.current == .single(a))
}

@Test func upcomingMatchesAdvanceAcrossPassEnd() {
    var queue = SlideQueue(photos: [photo("a"), photo("b"), photo("c")], settings: settings(order: .shuffled))
    for _ in 0..<20 {
        let expected = queue.upcoming
        queue.advance()
        #expect(queue.current == expected)
    }
}

@Test func shuffledPassShowsEveryPhotoOnce() {
    let photos = (0..<10).map { photo("p\($0)") }
    var queue = SlideQueue(photos: photos, settings: settings(order: .shuffled))
    var seen = [queue.current!]
    seen += drain(&queue, photos.count - 1)
    #expect(Set(seen.flatMap(\.photos).map(\.id)) == Set(photos.map(\.id)))
    #expect(seen.count == photos.count)
}

@Test func shuffledPassStartsDifferentFromLastShown() {
    let a = photo("a"), b = photo("b")
    var queue = SlideQueue(photos: [a, b], settings: settings(order: .shuffled))
    var last = queue.current!
    for _ in 0..<200 {
        queue.advance()
        #expect(queue.current != last)
        last = queue.current!
    }
}

@Test func collagePairsPortraitsInOrder() {
    let p1 = photo("p1", portrait: true), l1 = photo("l1"), p2 = photo("p2", portrait: true)
    let p3 = photo("p3", portrait: true), l2 = photo("l2")
    var queue = SlideQueue(photos: [p1, l1, p2, p3, l2], settings: settings(portrait: .collage))
    let pass = [queue.current!] + drain(&queue, 3)
    #expect(pass == [.single(l1), .pair(p1, p2), .single(l2), .single(p3)])
}

@Test func singleModeNeverPairs() {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true)
    var queue = SlideQueue(photos: [p1, p2], settings: settings(portrait: .single))
    #expect(drain(&queue, 2) == [.single(p2), .single(p1)])
}

@Test func applyOrderChangeKeepsCurrentAndDoesNotRepeatShownPhotos() {
    let photos = ["a", "b", "c", "d", "e"].map { photo($0) }
    var queue = SlideQueue(photos: photos, settings: settings(order: .sequential))
    queue.advance()
    let current = queue.current
    #expect(current == .single(photos[1]))
    queue.apply(settings(order: .shuffled))
    #expect(queue.current == current)
    let rest = drain(&queue, 3).flatMap(\.photos).map(\.id)
    #expect(Set(rest) == ["c", "d", "e"])
}

@Test func applyPortraitChangeRebuildsRestOfPass() {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true)
    let l1 = photo("l1"), l2 = photo("l2")
    var queue = SlideQueue(photos: [l1, p1, p2, l2], settings: settings(portrait: .single))
    queue.apply(settings(portrait: .collage))
    #expect(queue.current == .single(l1))
    #expect(drain(&queue, 2) == [.pair(p1, p2), .single(l2)])
}

@Test func applyOtherSettingsChangesNothing() {
    let photos = ["a", "b", "c"].map { photo($0) }
    var queue = SlideQueue(photos: photos, settings: settings(order: .sequential))
    queue.advance()
    let before = queue.upcoming
    var changed = settings(order: .sequential)
    changed.intervalSeconds = 60
    changed.showsDate = true
    changed.quality = .original
    queue.apply(changed)
    #expect(queue.current == .single(photos[1]))
    #expect(queue.upcoming == before)
}

@Test func collageOnCurrentPortraitPairsWithUnseenPortrait() {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true), l1 = photo("l1")
    var queue = SlideQueue(photos: [p1, p2, l1], settings: settings(portrait: .single))
    queue.apply(settings(portrait: .collage))
    #expect(queue.current == .pair(p1, p2))
    #expect(drain(&queue, 1) == [.single(l1)])
}

@Test func singleAgainAfterPairKeepsPartnerForGoingBack() {
    let p1 = photo("p1", portrait: true), p2 = photo("p2", portrait: true)
    var queue = SlideQueue(photos: [p1, p2], settings: settings(portrait: .collage))
    #expect(queue.current == .pair(p1, p2))
    queue.apply(settings(portrait: .single))
    #expect(queue.current == .single(p1))
    queue.goBack()
    #expect(queue.current == .single(p2))
}

@Test func applyAfterGoBackShowsEveryPhotoOnce() {
    let photos = ["a", "b", "c", "d"].map { photo($0) }
    var queue = SlideQueue(photos: photos, settings: settings(order: .sequential))
    queue.advance()
    queue.advance()
    queue.goBack()
    queue.apply(settings(order: .shuffled))
    queue.goBack()
    queue.goBack()
    let shownFirst = queue.current
    let pass = [shownFirst].compactMap { $0 } + drain(&queue, 3).compactMap { $0 }
    #expect(Set(pass.flatMap(\.photos).map(\.id)) == ["a", "b", "c", "d"])
    #expect(pass.count == 4)
}

@Test func shuffledAdvanceMovesVisiblePhotoOffPassStart() {
    let photos = ["a", "b", "c"].map { photo($0) }
    for _ in 0..<100 {
        var queue = SlideQueue(photos: photos, settings: settings(order: .shuffled))
        let first = queue.current!
        queue.advance(avoiding: Set(first.photos.map(\.id)))
        let second = queue.current!
        // The third slide fails to load, so the player moves on from the second one, which stays on screen.
        queue.advance(avoiding: Set(second.photos.map(\.id)))
        queue.advance(avoiding: Set(second.photos.map(\.id)))
        #expect(queue.current != second)
        let pass = [queue.current!] + drain(&queue, 2)
        #expect(Set(pass.flatMap(\.photos).map(\.id)) == ["a", "b", "c"])
        #expect(pass.count == 3)
    }
}

@Test func sequentialAdvanceIsNeverReordered() {
    let a = photo("a"), b = photo("b"), c = photo("c")
    var queue = SlideQueue(photos: [a, b, c], settings: settings(order: .sequential))
    queue.advance(avoiding: ["a"])
    queue.advance(avoiding: ["b"])
    queue.advance(avoiding: ["a"])
    #expect(queue.current == .single(a))
    #expect(drain(&queue, 2) == [.single(b), .single(c)])
}

@Test func shuffledCollagePartnerIsNotAlwaysTheSameOne() {
    let photos = ["a", "b", "c", "d"].map { photo($0, portrait: true) }
    var partners = Set<String>()
    for _ in 0..<30 {
        var queue = SlideQueue(photos: photos, settings: settings(order: .sequential, portrait: .single))
        queue.apply(settings(order: .shuffled, portrait: .collage))
        if case .pair(_, let partner) = queue.current {
            partners.insert(partner.id)
        }
    }
    #expect(partners.count > 1)
}

@Test func shuffledBoundaryNeverRepeatsAPhotoWhenADisjointSlideExists() {
    // Six portraits in collage make three pairs per pass; one pair is always disjoint from the pair on screen.
    let photos = (1...6).map { photo("p\($0)", portrait: true) }
    let all = Set(photos.map(\.id))
    for _ in 0..<50 {
        var queue = SlideQueue(photos: photos, settings: settings(order: .shuffled, portrait: .collage))
        var pass = [queue.current!]
        var visible = Set(queue.current!.photos.map(\.id))
        for step in 1...30 {
            queue.advance(avoiding: visible)
            let current = queue.current!
            if step % 3 == 0 {
                // Boundary: the finished pass shows every photo, and the new pass opens on a disjoint pair.
                #expect(pass.count == 3)
                #expect(Set(pass.flatMap(\.photos).map(\.id)) == all)
                #expect(!current.photos.contains { visible.contains($0.id) })
                pass = []
            }
            pass.append(current)
            visible = Set(current.photos.map(\.id))
        }
    }
}

@Test func previousThenNextReturnsToSameSlideWhenShuffled() {
    let photos = ["a", "b", "c"].map { photo($0) }
    for _ in 0..<100 {
        var queue = SlideQueue(photos: photos, settings: settings(order: .shuffled))
        queue.advance()
        let shown = queue.current!
        // Previous is still loading: the queue steps back, then forward while `shown` stays on screen.
        queue.goBack()
        queue.advance(avoiding: Set(shown.photos.map(\.id)))
        #expect(queue.current == shown)
    }
}
