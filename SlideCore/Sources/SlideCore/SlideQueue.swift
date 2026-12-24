import Foundation

/// Playback order over the photos. One pass shows every photo once; the next pass starts when the current one ends.
public struct SlideQueue: Sendable {
    private var photos: [Photo]
    /// Layout the queue was built with; read by the player to tell whether a layout change is needed.
    private(set) var settings: SlideshowSettings
    /// Slides of the current pass.
    private var slides: [Slide] = []
    private var index = 0
    /// Highest index shown in this pass; slides[0...reached] are seen.
    private var reached = 0
    /// The next pass, built when the current one starts so `upcoming` always matches `advance()`.
    private var following: [Slide] = []

    public init(photos: [Photo], settings: SlideshowSettings) {
        self.photos = photos
        self.settings = settings
        startPass(Self.makePass(photos, settings, avoid: nil))
    }

    public var current: Slide? {
        slides.isEmpty ? nil : slides[index]
    }

    public var upcoming: Slide? {
        index + 1 < slides.count ? slides[index + 1] : following.first
    }

    /// `visible`: ids of the photos on screen. A shuffled pass swaps such a slide for a later one, so the same photo is not shown twice in a row.
    public mutating func advance(avoiding visible: Set<String> = []) {
        guard !slides.isEmpty else { return }
        var entered = false
        if index + 1 < slides.count {
            index += 1
            entered = index > reached
            reached = max(reached, index)
        } else {
            startPass(following)
            entered = true
        }
        // Only a slide not seen yet in this pass may move; seen history keeps its order.
        guard entered, settings.order == .shuffled,
              slides[index].photos.contains(where: { visible.contains($0.id) }),
              let clear = ((index + 1)..<slides.count).first(where: { i in
                  !slides[i].photos.contains(where: { visible.contains($0.id) })
              })
        else { return }
        slides.swapAt(index, clear)
    }

    /// Stays put at the start of a pass.
    public mutating func goBack() {
        if index > 0 { index -= 1 }
    }

    /// Rebuilds the rest of the pass around the current slide. Seen slides stay seen; each photo appears once.
    /// `visible`: id of the photo really on screen, which stays current when a pair is split.
    public mutating func apply(_ new: SlideshowSettings, visible: String? = nil) {
        let rebuild = new.order != settings.order || new.portraitMode != settings.portraitMode
        settings = new
        guard rebuild, let now = current else { return }
        let seenSlides = Array(slides[0...reached])
        let seenIDs = Set(seenSlides.flatMap { $0.photos.map(\.id) })
        var history = seenSlides.enumerated().filter { $0.offset != index }.map(\.element)
        var unseen = Self.order(photos.filter { !seenIDs.contains($0.id) }, new)
        var shown = now
        switch now {
        case .pair(let left, let right) where new.portraitMode == .single:
            let (keep, other) = visible == right.id ? (right, left) : (left, right)
            history = history.flatMap(Self.singles)
            shown = .single(keep)
            history.append(.single(other))
        case .single(let photo) where new.portraitMode == .collage && photo.isPortrait:
            if let i = unseen.firstIndex(where: \.isPortrait) {
                shown = .pair(photo, unseen.remove(at: i))
            }
        default:
            if new.portraitMode == .single { history = history.flatMap(Self.singles) }
        }
        slides = history + [shown] + Self.pairing(unseen, new)
        index = history.count
        reached = index
        following = Self.makePass(photos, settings, avoid: slides.last?.photos.last?.id)
    }

    private static func singles(_ slide: Slide) -> [Slide] {
        if case .pair(let left, let right) = slide { return [.single(left), .single(right)] }
        return [slide]
    }

    private mutating func startPass(_ pass: [Slide]) {
        slides = pass
        index = 0
        reached = 0
        following = Self.makePass(photos, settings, avoid: pass.last?.photos.last?.id)
    }

    /// `avoid`: the last photo shown before this pass; a shuffled pass must not start with it.
    private static func makePass(_ photos: [Photo], _ settings: SlideshowSettings, avoid: String?) -> [Slide] {
        var slides = pairing(order(photos, settings), settings)
        if settings.order == .shuffled, photos.count > 1, let avoid, slides[0].photos.first?.id == avoid {
            if slides.count > 1 {
                slides.swapAt(0, 1)
            } else if case .pair(let left, let right) = slides[0] {
                slides[0] = .pair(right, left)
            }
        }
        return slides
    }

    private static func order(_ photos: [Photo], _ settings: SlideshowSettings) -> [Photo] {
        settings.order == .shuffled ? photos.shuffled() : photos
    }

    /// Slides for photos already in playback order. Collage pairs each portrait with the next unpaired one.
    private static func pairing(_ ordered: [Photo], _ settings: SlideshowSettings) -> [Slide] {
        var slides: [Slide] = []
        var waiting: Photo?
        for photo in ordered {
            guard settings.portraitMode == .collage, photo.isPortrait else {
                slides.append(.single(photo))
                continue
            }
            if let first = waiting {
                slides.append(.pair(first, photo))
                waiting = nil
            } else {
                waiting = photo
            }
        }
        if let waiting { slides.append(.single(waiting)) }
        return slides
    }
}
