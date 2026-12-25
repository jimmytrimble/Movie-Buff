import SwiftUI
import UIKit
import Vision
import UniformTypeIdentifiers

/// Principal class for the Share Extension (referenced by Info.plist).
///
/// The extension never shows the host app. It reads whatever the share sheet
/// hands us — selected text, a URL, a screenshot (OCR'd on-device), and/or a
/// video (frames OCR'd + narration transcribed on-device) — extracts movie/TV
/// titles on-device with Apple Intelligence, resolves them to real entries via
/// the server, and lets the user confirm before batch-saving to their list.
/// All in the share sheet overlay.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        let model = ShareModel(extensionContext: extensionContext)
        let host = UIHostingController(rootView: ShareRootView(model: model))
        host.view.backgroundColor = .clear

        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

// MARK: - View model

/// Drives the extension through its phases: read input → extract → resolve →
/// review → save. Lives on the main actor; all host-context work funnels here.
@MainActor
@Observable
final class ShareModel {
    enum Phase {
        case analyzing
        case analyzingVideo
        case identifying
        case review
        case empty
        case saving
        case done(count: Int)
        case signInRequired
        case premiumRequired
        case unavailable(String)
        case error(String)
    }

    private(set) var phase: Phase = .analyzing
    /// Titles literally found in the shared content — preselected.
    private(set) var matches: [ExtractedMovie] = []
    /// Titles inferred from context ("could it be one of these?") — never preselected.
    private(set) var suggestions: [ExtractedMovie] = []
    /// Identified candidates, best evidence first (subtitle clues → confident
    /// visual matches → visual guesses). One ranked list, never preselected.
    private(set) var visualGuesses: [ExtractedMovie] = []
    /// Why each identified candidate is in the list, keyed by imdbID — shown
    /// under the row so users can judge the evidence themselves.
    private(set) var evidenceByID: [String: String] = [:]
    /// True once identification ran — drives the "couldn't identify"
    /// messaging when it came up empty.
    private(set) var identifyAttempted = false
    /// The server's friendly reason when the identification service failed
    /// (not configured, busy, hiccup). Shown instead of the generic "couldn't
    /// name the show" so a service problem never masquerades as an analysis.
    private(set) var identifyFailureMessage: String?

    /// Adds an identified candidate unless it's already shown anywhere.
    private func appendCandidate(_ movie: ExtractedMovie, evidence: String) {
        let known = Set((matches + suggestions + visualGuesses).map(\.id))
        guard !known.contains(movie.id) else { return }
        visualGuesses.append(movie)
        evidenceByID[movie.id] = evidence
    }
    private(set) var unmatched: [String] = []
    /// imdbIDs the user has chosen to save (defaults to all explicit matches).
    var selected: Set<String> = []

    private weak var extensionContext: NSExtensionContext?

    init(extensionContext: NSExtensionContext?) {
        self.extensionContext = extensionContext
    }

    // MARK: Lifecycle

    func start() async {
        // Wake the server now (it may be cold on Render's free tier) so it's ready
        // by the time on-device extraction finishes and we call resolve.
        ShareAPI.warmUp()

        guard let token = ShareKeychain.readToken(), !token.isEmpty else {
            phase = .signInRequired
            return
        }
        let api = ShareAPI(token: token)

        let input = await gatherSharedInput()
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let canIdentify = input.stillImage != nil || input.screenshot != nil || input.videoURL != nil

        // The on-device extractor needs Apple Intelligence; server-side visual
        // identification doesn't, so only hard-stop when there's no image either.
        let extractorUnavailable = TitleExtractor.availability()
        if let extractorUnavailable, !canIdentify {
            phase = .unavailable(extractorUnavailable.message)
            return
        }
        guard !text.isEmpty || canIdentify else {
            phase = .error("Couldn't read that post. Try sharing a screenshot of it, or select and share the caption text.")
            return
        }

        // Video analysis may have flipped the phase; settle back to the generic
        // "Finding movies…" state while the model extracts titles.
        phase = .analyzing
        if !text.isEmpty, extractorUnavailable == nil {
            do {
                let titles = try await TitleExtractor().extractTitles(from: text)
                if !titles.isEmpty {
                    // Resolve named titles and inferred guesses separately so guesses
                    // can be offered without ever being preselected.
                    let explicit = titles.filter(\.isExplicit)
                    let guessed = titles.filter { !$0.isExplicit }
                    async let explicitResolved = explicit.isEmpty
                        ? ExtractResponse(matches: [], unmatched: [])
                        : api.resolveTitles(explicit)
                    async let guessedResolved = guessed.isEmpty
                        ? ExtractResponse(matches: [], unmatched: [])
                        : api.resolveTitles(guessed)

                    let (found, inferred) = try await (explicitResolved, guessedResolved)
                    matches = found.matches
                    let foundIDs = Set(found.matches.map(\.id))
                    suggestions = inferred.matches.filter { !foundIDs.contains($0.id) }
                    // Only report misses for titles that were actually in the post;
                    // a guess that doesn't resolve is just noise.
                    unmatched = found.unmatched
                    selected = Set(matches.map(\.id))
                }
            } catch let error as ShareAPIError {
                handle(error)
                return
            } catch {
                // Never surface a raw system error string to the user.
                phase = .error("We couldn't finish finding movies in that post. Please try again.")
                return
            }
        }

        // Identification pipeline, cheapest and most reliable first — results
        // merge into ONE ranked list (best evidence first), never preselected:
        //   1. FREE + decisive: subtitle speaker tags ("[Chimney]") looked up
        //      on Wikipedia, grounded on-device. Runs whenever tags exist —
        //      even alongside text matches, since it often names the real show
        //      when the caption only produced lookalikes.
        //   2. FREE: Apple's on-device vision over the still (iOS 27+).
        //   3. PAID (optional): server Claude vision — only when nothing else
        //      worked, and only if the server has a key configured.
        let clues = CharacterClueResolver.speakerTags(in: input.text)
        if !clues.isEmpty {
            phase = .identifying
            identifyAttempted = true
            let findings = await CharacterClueResolver().findShows(for: clues)
            do {
                for finding in findings {
                    let resolved = try await api.resolveTitles(finding.titles)
                    for movie in resolved.matches {
                        appendCandidate(movie, evidence: "The subtitles name “\(finding.clue)”")
                    }
                }
            } catch let error as ShareAPIError {
                switch error {
                case .notSignedIn, .premiumRequired:
                    if matches.isEmpty && suggestions.isEmpty {
                        handle(error)
                        return
                    }
                case .server:
                    break
                }
            } catch {}
        }

        // Visual identification — runs whenever the post has imagery and the
        // clue pass didn't already name the show. Text matches do NOT skip
        // it: meme captions produce confident-looking but wrong "found in
        // the post" titles (a caption containing "Big Stan" grounded that
        // movie while the clip was 9-1-1), and the still is the only
        // evidence that can correct them. Free on-device tier first; the
        // paid server tier still only fires when nothing confident exists.
        if visualGuesses.isEmpty, canIdentify {
            phase = .identifying

            let stillData = stillImageData(for: input)
            var frames: [CGImage] = []
            if let stillData, let cgImage = UIImage(data: stillData)?.cgImage {
                frames = [cgImage]
            } else if let videoURL = input.videoURL {
                frames = await VideoAnalyzer().representativeFrames(from: videoURL)
            }

            if !frames.isEmpty {
                identifyAttempted = true

                // Downscaled JPEGs for the (optional) server tier: the still
                // itself, or up to 3 frames sampled across the clip — several
                // frames of the same clip identify a show far better than one.
                let serverFrames: [Data] = stillData.map { [$0] }
                    ?? frames.prefix(3).compactMap { Self.downscaledJPEG(from: UIImage(cgImage: $0)) }

                // Tier 1 — free, on-device, private, run over every sampled
                // frame (deduped). Image prompting needs iOS 27; older
                // devices fall straight through to the server.
                var confidentTitles: [TitleGuess] = []
                var guessTitles: [TitleGuess] = []
                if #available(iOS 27.0, *) {
                    var seenTitles = Set<String>()
                    for frame in frames {
                        guard let found = await StillIdentifier().identify(image: frame, caption: input.captionHint) else { continue }
                        for candidate in found where seenTitles.insert(candidate.title.lowercased()).inserted {
                            let guess = TitleGuess(title: candidate.title, year: candidate.year, isExplicit: false)
                            if candidate.isConfident {
                                confidentTitles.append(guess)
                            } else {
                                guessTitles.append(guess)
                            }
                        }
                    }
                }

                do {
                    if !confidentTitles.isEmpty {
                        for movie in try await api.resolveTitles(confidentTitles).matches {
                            appendCandidate(movie, evidence: "Recognized in the video still")
                        }
                    }

                    // Tier 2 — server vision model, only when the free tiers
                    // couldn't identify it. A 503 ("not configured") or other
                    // hiccup degrades silently to whatever we have.
                    if visualGuesses.isEmpty, !serverFrames.isEmpty {
                        do {
                            let identified = try await api.identifyImages(serverFrames, context: input.captionHint)
                            let ranked = identified.matches.filter { $0.confidence == "high" }
                                + identified.matches.filter { $0.confidence != "high" }
                            for match in ranked {
                                appendCandidate(
                                    match.movie,
                                    evidence: match.confidence == "high"
                                        ? "Recognized in the video still"
                                        : "Guess from the video still"
                                )
                            }
                            for title in identified.unmatched where !unmatched.contains(title) {
                                unmatched.append(title)
                            }
                        } catch let error as ShareAPIError {
                            switch error {
                            case .notSignedIn, .premiumRequired:
                                throw error
                            case .server(let message):
                                identifyFailureMessage = message
                            }
                        }
                    }

                    // On-device guesses that resolve to real titles ride along,
                    // ranked last; unresolved guesses are dropped as noise.
                    if !guessTitles.isEmpty, let resolved = try? await api.resolveTitles(guessTitles) {
                        for movie in resolved.matches {
                            appendCandidate(movie, evidence: "Guess from the video still")
                        }
                    }
                } catch let error as ShareAPIError {
                    // Sign-in/premium walls matter when identification is the
                    // only path to a result; otherwise keep what we found.
                    switch error {
                    case .notSignedIn, .premiumRequired:
                        if matches.isEmpty && suggestions.isEmpty {
                            handle(error)
                            return
                        }
                    case .server:
                        break
                    }
                } catch {
                    // Network hiccup — fall through to whatever was found.
                }
            }
        }

        phase = (matches.isEmpty && suggestions.isEmpty && visualGuesses.isEmpty)
            ? .empty
            : .review
    }

    func toggle(_ movie: ExtractedMovie) {
        if selected.contains(movie.id) {
            selected.remove(movie.id)
        } else {
            selected.insert(movie.id)
        }
    }

    func save() async {
        guard let token = ShareKeychain.readToken(), !token.isEmpty else {
            phase = .signInRequired
            return
        }
        let chosen = (matches + suggestions + visualGuesses).filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return }

        phase = .saving
        do {
            try await ShareAPI(token: token).saveMovies(chosen)
            phase = .done(count: chosen.count)
            // Let the success animation play before dismissing.
            try? await Task.sleep(for: .seconds(1.8))
            finish()
        } catch let error as ShareAPIError {
            handle(error)
        } catch {
            // Never surface a raw system error string to the user.
            phase = .error("We couldn't save those just now. Please try again in a moment.")
        }
    }

    private func handle(_ error: ShareAPIError) {
        switch error {
        case .notSignedIn: phase = .signInRequired
        case .premiumRequired: phase = .premiumRequired
        case .server(let message): phase = .error(message)
        }
    }

    func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    func cancel() {
        extensionContext?.cancelRequest(
            withError: NSError(domain: "com.moviebuff.share", code: 0)
        )
    }

    /// Opens the host app (optionally deep-linking to the paywall) so the user
    /// can sign in or subscribe, then dismisses the extension.
    func openApp(path: String) {
        if let url = URL(string: "moviebuff://\(path)") {
            extensionContext?.open(url)
        }
        finish()
    }

    // MARK: Input gathering

    /// Everything the share sheet gave us, in the forms the pipeline needs.
    private struct SharedInput {
        /// Labeled text sections for on-device title extraction.
        var text: String = ""
        /// The post's `og:image`, downloaded — for video posts this is a frame
        /// of the video. OCR'd during gathering (burned-in subtitles are the
        /// best clue there is) and reused for visual identification.
        var stillImage: UIImage?
        /// First shared image (screenshot), reused for visual identification.
        var screenshot: UIImage?
        /// Local file of the post's video — either shared directly or
        /// downloaded from the page's `og:video`. Lets visual identification
        /// sample frames across the whole clip instead of one still.
        var videoURL: URL?
        /// Short caption text sent as a hint alongside the still.
        var captionHint: String?
    }

    /// Collects every usable piece of the shared items: the share sheet's
    /// attributed text, plain-text attachments, OCR of any shared image, and —
    /// for a shared video — on-screen text plus narration. Shared URLs are NOT
    /// fed to the model as raw strings (a bare link has no movie signal and
    /// invites hallucination); instead their link-preview metadata is fetched,
    /// which is where Threads/X/Instagram put the post's caption — and, for
    /// video posts, a still frame (`og:image`) used for visual identification.
    private func gatherSharedInput() async -> SharedInput {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return SharedInput() }

        var captions: [String] = []
        var media: [String] = []
        var urls: [URL] = []
        var stillURL: URL?
        var stillImage: UIImage?
        var screenshot: UIImage?
        var videoFileURL: URL?

        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty {
                // Some hosts put the post URL here instead of the caption.
                if let url = Self.asWebURL(text) {
                    urls.append(url)
                } else {
                    captions.append(text)
                }
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.audiovisualContent.identifier) {
                    // A shared video: sample frames (OCR) + transcribe narration on-device.
                    // Slower than text/image, so surface a dedicated status.
                    if let videoURL = await loadVideo(from: provider) {
                        phase = .analyzingVideo
                        if videoFileURL == nil { videoFileURL = videoURL }
                        let text = await VideoAnalyzer().analyze(url: videoURL)
                        if !text.isEmpty { media.append(text) }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await loadImage(from: provider) {
                        if screenshot == nil { screenshot = image }
                        if let text = await recognizeText(in: image) {
                            media.append(text)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(from: provider) {
                        // Some hosts share the post URL as plain text.
                        if let url = Self.asWebURL(text) {
                            urls.append(url)
                        } else {
                            captions.append(text)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider) {
                        urls.append(url)
                    }
                }
            }
        }

        // Threads/X/IG usually share ONLY the post URL — the caption lives in the
        // page's OpenGraph tags. Fetch it (first couple of links is plenty),
        // keeping the first og:image (the video still) for identification.
        var previews: [String] = []
        if !urls.isEmpty {
            phase = .analyzing
            let fetcher = LinkMetadataFetcher()
            var remoteVideoURL: URL?
            for url in urls.prefix(2) {
                guard let preview = await fetcher.preview(for: url) else { continue }
                if let text = preview.text { previews.append(text) }
                if stillURL == nil { stillURL = preview.imageURL }
                if remoteVideoURL == nil { remoteVideoURL = preview.videoURL }
            }

            // Some platforms (TikTok especially) expose the video file itself
            // in their metadata. Pull it down (capped + content-sniffed) and
            // analyze the WHOLE clip — on-screen text, subtitles, narration —
            // instead of settling for the one still the platform chose.
            if videoFileURL == nil, let remoteVideoURL {
                phase = .analyzingVideo
                if let file = await fetcher.downloadVideo(from: remoteVideoURL) {
                    videoFileURL = file
                    // Frame OCR only: on-screen text (subtitles!) is the
                    // signal here, and skipping transcription keeps the
                    // share sheet snappy for link shares.
                    let text = await VideoAnalyzer().analyze(url: file, transcribeNarration: false)
                    if !text.isEmpty { media.append(text) }
                }
            }

            // Download and OCR the post's still (the og:image video frame).
            // Burned-in subtitles there — speaker tags like "[Chimney]" — are
            // the single best free clue to an unnamed show, and screenshots
            // already get this treatment. The image is kept for the visual
            // identification tiers so it's only fetched once.
            if let stillURL, stillImage == nil,
               let data = await fetcher.imageData(from: stillURL),
               let image = UIImage(data: data) {
                stillImage = image
                if let text = await recognizeText(in: image) {
                    media.append(text)
                }
            }
        }

        var sections: [String] = []
        if !captions.isEmpty {
            sections.append("POST TEXT:\n" + captions.joined(separator: "\n"))
        }
        if !previews.isEmpty {
            sections.append("LINK PREVIEW (page title + caption):\n" + previews.joined(separator: "\n"))
        }
        if !media.isEmpty {
            sections.append("FROM THE IMAGE/VIDEO (on-screen text + narration):\n" + media.joined(separator: "\n"))
        }

        let hint = (previews + captions).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SharedInput(
            text: sections.joined(separator: "\n\n"),
            stillImage: stillImage,
            screenshot: screenshot,
            videoURL: videoFileURL,
            captionHint: hint.isEmpty ? nil : String(hint.prefix(400))
        )
    }

    /// Produces the downscaled JPEG sent for visual identification: the post's
    /// og:image still when available (already downloaded during gathering),
    /// else the shared screenshot itself.
    private func stillImageData(for input: SharedInput) -> Data? {
        if let still = input.stillImage,
           let jpeg = Self.downscaledJPEG(from: still) {
            return jpeg
        }
        if let screenshot = input.screenshot,
           let jpeg = Self.downscaledJPEG(from: screenshot) {
            return jpeg
        }
        return nil
    }

    /// Re-encodes an image at ≤1024px on its longest side — plenty for show
    /// identification while keeping upload (and server analysis) cheap.
    private nonisolated static func downscaledJPEG(from image: UIImage, maxDimension: CGFloat = 1024) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        guard scale < 1 else { return image.jpegData(compressionQuality: 0.7) }
        let target = CGSize(
            width: (size.width * scale).rounded(.down),
            height: (size.height * scale).rounded(.down)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.7)
    }

    /// A shared plain-text payload that is really just a web link.
    private nonisolated static func asWebURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(" "), !trimmed.contains("\n"),
              trimmed.lowercased().hasPrefix("http"),
              let url = URL(string: trimmed), url.host != nil else { return nil }
        return url
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                continuation.resume(returning: item as? String)
            }
        }
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                continuation.resume(returning: item as? URL)
            }
        }
    }

    /// Resolves a shared video attachment to a readable file URL, copied into our
    /// own temp dir so it stays valid for the duration of analysis.
    private func loadVideo(from provider: NSItemProvider) async -> URL? {
        let typeID = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            ? UTType.movie.identifier
            : UTType.audiovisualContent.identifier
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeID) { item, _ in
                switch item {
                case let url as URL:
                    continuation.resume(returning: Self.copyToTemp(url))
                case let data as Data:
                    continuation.resume(returning: Self.writeTemp(data))
                default:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func copyToTemp(_ url: URL) -> URL? {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            // Fall back to the original URL; it may still be readable.
            return url
        }
    }

    private nonisolated static func writeTemp(_ data: Data, ext: String = "mov") -> URL? {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        do {
            try data.write(to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private func loadImage(from provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier) { item, _ in
                switch item {
                case let image as UIImage:
                    continuation.resume(returning: image)
                case let url as URL:
                    continuation.resume(returning: (try? Data(contentsOf: url)).flatMap(UIImage.init))
                case let data as Data:
                    continuation.resume(returning: UIImage(data: data))
                default:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Runs on-device text recognition (Vision) over a shared screenshot so we
    /// can analyze posts from platforms that only share an image, not a caption.
    /// Shares the implementation used for video frames.
    private func recognizeText(in image: UIImage) async -> String? {
        guard let cgImage = image.cgImage else { return nil }
        return await VideoAnalyzer.recognizeText(in: cgImage)
    }
}

// MARK: - Root view

struct ShareRootView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Add to Movie Buff")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { model.cancel() }
                    }
                    if case .review = model.phase {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await model.save() } }
                                .disabled(model.selected.isEmpty)
                        }
                    }
                }
        }
        .task { await model.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .analyzing:
            StatusView(systemImage: "sparkles", title: "Finding movies…", spinner: true)
        case .analyzingVideo:
            StatusView(
                systemImage: "film",
                title: "Analyzing video…",
                subtitle: "Reading on-screen text and narration on-device.",
                spinner: true
            )
        case .identifying:
            StatusView(
                systemImage: "sparkles",
                title: "Identifying the show…",
                subtitle: "Analyzing stills from the post.",
                spinner: true
            )
        case .saving:
            StatusView(systemImage: "square.and.arrow.down", title: "Saving…", spinner: true)
        case .done(let count):
            SavedSuccessView(count: count)
        case .empty:
            StatusView(
                systemImage: model.identifyAttempted ? "questionmark.video" : "film",
                title: model.identifyAttempted ? "Couldn't identify the title" : "No movies found",
                subtitle: model.identifyAttempted
                    ? (model.identifyFailureMessage ?? "We couldn't confidently name the show in this post.")
                    : "We couldn't spot any movies or shows in that post."
            )
        case .signInRequired:
            UpsellView(
                icon: "person.crop.circle",
                title: "Sign in to save",
                message: "Sign in to Movie Buff, then share a post to add movies to your list.",
                actionTitle: "Open Movie Buff",
                action: { model.openApp(path: "signin") },
                dismiss: { model.cancel() }
            )
        case .premiumRequired:
            UpsellView(
                icon: "sparkles",
                title: "Save movies from anywhere",
                message: "Movie Buff Premium spots the movies in any post — captions or screenshots — and saves them to your list in one tap.",
                actionTitle: "See Premium",
                action: { model.openApp(path: "premium") },
                dismiss: { model.cancel() }
            )
        case .unavailable(let message):
            StatusView(systemImage: "wand.and.stars", title: "Apple Intelligence needed", subtitle: message, tint: .orange)
        case .error(let message):
            StatusView(systemImage: "exclamationmark.triangle", title: "Something went wrong", subtitle: message, tint: .orange)
        case .review:
            reviewList
        }
    }

    private var reviewList: some View {
        List {
            // Honesty first: when identification ran and nothing was confident,
            // say so plainly before offering any guesses. (Skipped when the
            // post text itself named a title — a notice above a found match
            // would only confuse.)
            if model.identifyAttempted && model.visualGuesses.isEmpty && model.matches.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "questionmark.video")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Couldn't identify the title")
                                .font(.subheadline.weight(.semibold))
                            Text(model.identifyFailureMessage ?? "We couldn't confidently name the show in this post.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if !model.matches.isEmpty {
                Section {
                    ForEach(model.matches) { movie in
                        Button {
                            model.toggle(movie)
                        } label: {
                            MovieRow(movie: movie, isSelected: model.selected.contains(movie.id))
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Found in the post · \(model.selected.count) selected")
                }
            }

            if !model.suggestions.isEmpty {
                Section {
                    ForEach(model.suggestions) { movie in
                        Button {
                            model.toggle(movie)
                        } label: {
                            MovieRow(movie: movie, isSelected: model.selected.contains(movie.id))
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(model.matches.isEmpty ? "Could it be one of these?" : "Maybe also mentioned")
                } footer: {
                    Text("Best guesses from the post's context — tap any you want to save.")
                }
            }

            if !model.visualGuesses.isEmpty {
                Section {
                    ForEach(model.visualGuesses) { movie in
                        Button {
                            model.toggle(movie)
                        } label: {
                            MovieRow(
                                movie: movie,
                                isSelected: model.selected.contains(movie.id),
                                evidence: model.evidenceByID[movie.id]
                            )
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Looks like it could be")
                } footer: {
                    Text("Ranked by the clues under each title — double-check before saving.")
                }
            }

            if !model.unmatched.isEmpty {
                Section("Couldn't find") {
                    ForEach(model.unmatched, id: \.self) { title in
                        Text(title)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                }
            }
        }
    }
}

// MARK: - Subviews

/// Brand gold for the extension (the app's Theme isn't available in this target).
private let shareGold = Color(red: 0.94, green: 0.72, blue: 0.10)
private let shareGoldSoft = Color(red: 0.78, green: 0.58, blue: 0.08)

/// Playful confirmation after movies are saved — a gold bookmark that springs in
/// with a pulsing ring and a checkmark, so the save feels rewarding.
private struct SavedSuccessView: View {
    let count: Int
    @State private var pop = false
    @State private var ring = false
    @State private var check = false

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .stroke(shareGold.opacity(0.5), lineWidth: 3)
                    .frame(width: 128, height: 128)
                    .scaleEffect(ring ? 1.35 : 0.7)
                    .opacity(ring ? 0 : 1)
                Circle()
                    .fill(LinearGradient(colors: [shareGold, shareGoldSoft],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 96, height: 96)
                    .shadow(color: shareGold.opacity(0.5), radius: 16, y: 4)
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(.black)
                    .scaleEffect(pop ? 1 : 0.3)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .black))
                    .foregroundStyle(.black)
                    .offset(x: 26, y: -26)
                    .scaleEffect(check ? 1 : 0.01)
                    .opacity(check ? 1 : 0)
            }
            .scaleEffect(pop ? 1 : 0.6)

            VStack(spacing: 4) {
                Text("Added to your list").font(.headline)
                Text("\(count) \(count == 1 ? "movie" : "movies") saved")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .opacity(pop ? 1 : 0)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { pop = true }
            withAnimation(.easeOut(duration: 1.0).delay(0.15)) { ring = true }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.5).delay(0.35)) { check = true }
        }
    }
}

private struct StatusView: View {
    let systemImage: String
    let title: String
    var subtitle: String? = nil
    var spinner: Bool = false
    var tint: Color = .accentColor

    var body: some View {
        VStack(spacing: 16) {
            if spinner {
                ProgressView()
                    .controlSize(.large)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 44))
                    .foregroundStyle(tint)
            }
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Branded call-to-action shown when the user needs to sign in or subscribe —
/// a friendly screen instead of a raw error.
private struct UpsellView: View {
    let icon: String
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button(action: action) {
                Text(actionTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Not now", action: dismiss)
                .font(.subheadline)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MovieRow: View {
    let movie: ExtractedMovie
    let isSelected: Bool
    /// Why this row is being suggested (identification sections only).
    var evidence: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            poster
            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.body)
                    .lineLimit(2)
                if let year = movie.year, year != "N/A" {
                    Text(year)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let evidence {
                    Text(evidence)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
        }
        .contentShape(Rectangle())
    }

    private var poster: some View {
        AsyncImage(url: movie.posterURL) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Rectangle()
                .fill(.quaternary)
                .overlay(Image(systemName: "film").foregroundStyle(.secondary))
        }
        .frame(width: 46, height: 69)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
