import SwiftUI
import SwiftData
import CoreGraphics

/// Shows image data decoded off the main actor at no more than `maxPixelSize`,
/// through a shared in-memory cache, so list rows and avatars don't re-decode a
/// photo on every render. Shows `placeholder` while decoding or when there's no
/// image.
struct CachedPhotoView<Content: View, Placeholder: View>: View {
    let data: Data?
    let maxPixelSize: Int
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var decoded: DecodedImage?

    init(
        data: Data?,
        maxPixelSize: Int = ImageProcessing.thumbnailMaxPixelSize,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.data = data
        self.maxPixelSize = maxPixelSize
        self.content = content
        self.placeholder = placeholder
    }

    private var cacheKey: String? {
        data.map { PhotoDecodeCache.key(for: $0, maxPixelSize: maxPixelSize) }
    }

    var body: some View {
        let key = cacheKey
        let image = key.flatMap { k in decoded?.key == k ? decoded?.image : PhotoDecodeCache.shared.image(forKey: k) }
        Group {
            if let image {
                content(Image(decorative: image, scale: 1))
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            guard let key, let data else { decoded = nil; return }
            let cache = PhotoDecodeCache.shared
            let generation = cache.generation
            if let cached = cache.image(forKey: key) {
                decoded = DecodedImage(key: key, image: cached)
                return
            }
            let size = maxPixelSize
            let image = await Task.detached(priority: .userInitiated) {
                ImageProcessing.downsampledCGImage(from: data, maxPixelSize: size)
            }.value
            guard !Task.isCancelled, let image,
                  cache.setImage(image, forKey: key, generation: generation) else { return }
            decoded = DecodedImage(key: key, image: image)
        }
    }

    private struct DecodedImage {
        let key: String
        let image: CGImage
    }
}

/// Decoded images keyed by a fingerprint of their source data and target size.
final class PhotoDecodeCache: @unchecked Sendable {
    static let shared = PhotoDecodeCache()

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let lock = NSLock()
    private var currentGeneration: UInt64 = 0

    var generation: UInt64 {
        lock.withLock { currentGeneration }
    }

    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    /// A decode already in progress during erasure must not repopulate the cache.
    func setImage(_ image: CGImage, forKey key: String, generation: UInt64) -> Bool {
        lock.withLock {
            guard generation == currentGeneration else { return false }
            cache.setObject(Entry(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
            return true
        }
    }

    func removeAll() {
        lock.withLock {
            currentGeneration &+= 1
            cache.removeAllObjects()
        }
    }

    /// A cheap content fingerprint: the length plus a hash of the head and tail.
    /// Image headers are often identical, but the end of the compressed data
    /// differs between any two pictures.
    static func key(for data: Data, maxPixelSize: Int) -> String {
        var hasher = Hasher()
        hasher.combine(data.count)
        data.prefix(256).withUnsafeBytes { hasher.combine(bytes: $0) }
        data.suffix(4096).withUnsafeBytes { hasher.combine(bytes: $0) }
        return "\(maxPixelSize)-\(data.count)-\(hasher.finalize())"
    }
}

// MARK: - Thumbnail backfill

/// A model with a full-size photo in external storage and a small inline thumbnail.
protocol PhotoThumbnailOwner: PersistentModel {
    var photoData: Data? { get set }
    var thumbnailData: Data? { get set }
}

extension Horse: PhotoThumbnailOwner {}
extension FeedProduct: PhotoThumbnailOwner {}

@MainActor
enum ThumbnailBackfill {
    private static var inFlight: [PersistentIdentifier: Task<Data?, Never>] = [:]

    /// Records saved before thumbnails existed (or synced from an older build)
    /// have a photo but no thumbnail. Make one, save it off the main actor in a
    /// context of its own, so `context` is never changed or saved, and return it.
    /// `encode` is replaceable so tests can act while encoding is in flight.
    @discardableResult
    static func ensureThumbnail<Owner: PhotoThumbnailOwner>(
        for owner: Owner,
        in context: ModelContext,
        encode: @escaping @Sendable (Data) -> Data? = { ImageProcessing.thumbnailJPEG(from: $0) }
    ) async -> Data? {
        guard owner.thumbnailData == nil else { return nil }
        let id = owner.persistentModelID
        // The same record can be on screen twice (sidebar and list).
        if let running = inFlight[id] { return await running.value }
        guard let photo = owner.photoData else { return nil }
        // `owner` may be deleted during the await: don't touch it after this.
        let container = context.container
        let task = Task.detached(priority: .utility) { () -> Data? in
            guard let thumbnail = encode(photo) else {
                BarnHubLogger.warning("Thumbnail backfill: photo could not be decoded")
                return nil
            }
            let background = ModelContext(container)
            background.autosaveEnabled = false
            // The record may have been deleted or given a new photo meanwhile.
            guard let live: Owner = background.existingModel(for: id), live.photoData == photo else { return nil }
            if let saved = live.thumbnailData { return saved }
            live.thumbnailData = thumbnail
            do {
                // Not `saveWithLogging`: a thumbnail needs no reminder reconcile.
                try background.save()
            } catch {
                BarnHubLogger.error("Thumbnail backfill: save failed \(BarnHubLogger.errorSummary(error))")
            }
            return thumbnail
        }
        inFlight[id] = task
        defer { inFlight[id] = nil }
        let thumbnail = await task.value
        // Fetching refreshes `context`'s copy, if it has no unsaved edits, so a
        // later edit of the record doesn't save the old empty thumbnail over this one.
        _ = try? context.fetch(FetchDescriptor<Owner>(predicate: #Predicate { $0.persistentModelID == id }))
        return thumbnail
    }
}

/// The thumbnail of a horse or feed product, made the first time it's shown if
/// the record has none.
struct ThumbnailPhotoView<Owner: PhotoThumbnailOwner, Content: View, Placeholder: View>: View {
    let owner: Owner
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @Environment(\.modelContext) private var modelContext
    /// A save in another context doesn't redraw this view, so keep the result.
    @State private var backfilled: Data?

    var body: some View {
        CachedPhotoView(data: owner.thumbnailData ?? backfilled, content: content, placeholder: placeholder)
            .task(id: owner.persistentModelID) {
                backfilled = await ThumbnailBackfill.ensureThumbnail(for: owner, in: modelContext)
            }
            // A removed or replaced photo must not fall back to the old result.
            .onChange(of: owner.thumbnailData) { backfilled = nil }
    }
}

/// A photo edit belongs to the form until Save. An unchanged draft must not
/// overwrite a photo or thumbnail that arrived from another device meanwhile.
@MainActor
@Observable
final class PhotoDraft {
    private(set) var data: Data?
    private var thumbnail: Data?
    private var changed = false
    private var task: Task<Void, Never>?
    var isLoading: Bool { task != nil }

    func load(_ original: Data?) {
        guard !changed else { return }
        data = original
    }

    func replace(using process: @escaping @MainActor () async -> ImageProcessing.ProcessedPhoto?,
                 onFailure: @escaping @MainActor () -> Void) {
        cancel()
        task = Task {
            guard !Task.isCancelled else { return }
            let result = await process()
            guard !Task.isCancelled else { return }
            task = nil
            guard let result else { onFailure(); return }
            data = result.photo
            thumbnail = result.thumbnail
            changed = true
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func remove() {
        cancel()
        data = nil
        thumbnail = nil
        changed = true
    }

    func apply(to owner: some PhotoThumbnailOwner) {
        guard changed else { return }
        owner.photoData = data
        owner.thumbnailData = thumbnail
    }
}
