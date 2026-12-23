import SwiftUI
import CoreImage
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Poster tinting

/// Extracts a single ambient color from artwork (the Apple-Music-now-playing
/// trick): average the whole image, then clamp brightness so it works as a
/// background wash behind light or dark content.
nonisolated enum PosterTint {
    static func averageColor(from data: Data) -> Color? {
        guard let ciImage = CIImage(data: data) else { return nil }
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ciImage,
            kCIInputExtentKey: CIVector(cgRect: ciImage.extent),
        ]), let output = filter.outputImage else { return nil }

        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(output, toBitmap: &bitmap, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)

        var r = Double(bitmap[0]) / 255
        var g = Double(bitmap[1]) / 255
        var b = Double(bitmap[2]) / 255
        // Keep it in ambiance territory: dim near-white results, lift near-black
        // ones, so the wash never fights the text or vanishes entirely.
        let brightness = (r + g + b) / 3
        if brightness > 0.62 {
            let scale = 0.62 / brightness
            r *= scale; g *= scale; b *= scale
        } else if brightness < 0.14 {
            let lift = 0.14 - brightness
            r += lift; g += lift; b += lift
        }
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - Image caching

/// Shared cache stack for artwork (posters, backdrops, avatars, stills).
///
/// `AsyncImage` gives no control over caching, so fast scrolls re-fetch the same
/// posters over and over. This session routes every image through a large shared
/// `URLCache` (disk + memory) with `returnCacheDataElseLoad` — poster art is
/// immutable, so stale-while-offline is exactly what we want — plus a decoded
/// `UIImage` memory cache so cells reuse without re-decoding JPEG bytes.
nonisolated enum ImageCache {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    /// Decoded images, so scrolling back through a grid is instant.
    static let decoded: NSCache<NSURL, PlatformImage> = {
        let cache = NSCache<NSURL, PlatformImage>()
        cache.countLimit = 300
        return cache
    }()
}

#if canImport(UIKit)
typealias PlatformImage = UIImage
#else
typealias PlatformImage = NSImage
#endif

private func makeImage(_ platformImage: PlatformImage) -> Image {
    #if canImport(UIKit)
    Image(uiImage: platformImage)
    #else
    Image(nsImage: platformImage)
    #endif
}

// MARK: - CachedAsyncImage

/// Drop-in replacement for `AsyncImage` backed by `ImageCache`. Mirrors both
/// AsyncImage initializers (phase-based, and content + placeholder) so call
/// sites swap by renaming only.
struct CachedAsyncImage<Content: View>: View {
    private let url: URL?
    private let content: (AsyncImagePhase) -> Content

    @State private var phase: AsyncImagePhase
    /// The url the current `phase` was produced for, so a url change at the same
    /// view identity resets the phase instead of keeping the previous image.
    @State private var phaseURL: URL?

    init(url: URL?, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.content = content
        _phaseURL = State(initialValue: url)
        // Synchronous fast path: already-decoded images render on first layout,
        // so cached grids never flash their placeholders.
        if let url {
            if let hit = ImageCache.decoded.object(forKey: url as NSURL) {
                _phase = State(initialValue: .success(makeImage(hit)))
            } else {
                _phase = State(initialValue: .empty)
            }
        } else {
            // No URL will ever load — report failure immediately so call sites
            // show their fallback instead of a spinner that never resolves.
            _phase = State(initialValue: .failure(URLError(.badURL)))
        }
    }

    var body: some View {
        content(phase)
            .task(id: url) { await load() }
    }

    private func load() async {
        // The url changed under the same view identity: the current phase shows
        // the OLD url's image, so drop it right away (placeholder, or the new
        // url's cached image) rather than letting the stale poster linger.
        if phaseURL != url {
            phaseURL = url
            if let url, let hit = ImageCache.decoded.object(forKey: url as NSURL) {
                phase = .success(makeImage(hit))
            } else {
                phase = (url == nil) ? .failure(URLError(.badURL)) : .empty
            }
        }
        guard let url else {
            if case .failure = phase {} else { phase = .failure(URLError(.badURL)) }
            return
        }
        if let hit = ImageCache.decoded.object(forKey: url as NSURL) {
            phase = .success(makeImage(hit))
            return
        }
        do {
            let (data, _) = try await ImageCache.session.data(from: url)
            guard !Task.isCancelled else { return }
            guard let decoded = PlatformImage(data: data) else {
                phase = .failure(URLError(.cannotDecodeContentData))
                return
            }
            ImageCache.decoded.setObject(decoded, forKey: url as NSURL)
            // Anti-flicker applies only to a same-url refresh: the phase was reset
            // above whenever the url changed, so a fresh url's image always lands.
            if case .success = phase {} else {
                phase = .success(makeImage(decoded))
            }
        } catch {
            guard !Task.isCancelled else { return }
            if case .success = phase {} else {
                phase = .failure(error)
            }
        }
    }
}

extension CachedAsyncImage where Content == AnyView {
    /// Mirrors `AsyncImage(url:content:placeholder:)`.
    init<I: View, P: View>(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> I,
        @ViewBuilder placeholder: @escaping () -> P
    ) {
        // Plain closure (not @ViewBuilder) so both branches erase to AnyView.
        let resolve: (AsyncImagePhase) -> AnyView = { phase in
            if let image = phase.image { return AnyView(content(image)) }
            return AnyView(placeholder())
        }
        self.init(url: url, content: resolve)
    }
}
