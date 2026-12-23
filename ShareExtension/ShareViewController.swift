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

        // On-device model has to be ready before anything else.
        if let unavailable = TitleExtractor.availability() {
            phase = .unavailable(unavailable.message)
            return
        }
        guard let token = ShareKeychain.readToken(), !token.isEmpty else {
            phase = .signInRequired
            return
        }

        let text = await gatherSharedText()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .error("Couldn't read that post. Try sharing a screenshot of it, or select and share the caption text.")
            return
        }

        // Video analysis may have flipped the phase; settle back to the generic
        // "Finding movies…" state while the model extracts titles.
        phase = .analyzing
        do {
            let titles = try await TitleExtractor().extractTitles(from: text)
            guard !titles.isEmpty else {
                phase = .empty
                return
            }

            // Resolve named titles and inferred guesses separately so guesses can
            // be offered without ever being preselected.
            let explicit = titles.filter(\.isExplicit)
            let guessed = titles.filter { !$0.isExplicit }
            let api = ShareAPI(token: token)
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
            phase = (matches.isEmpty && suggestions.isEmpty) ? .empty : .review
        } catch let error as ShareAPIError {
            handle(error)
        } catch {
            // Never surface a raw system error string to the user.
            phase = .error("We couldn't finish finding movies in that post. Please try again.")
        }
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
        let chosen = (matches + suggestions).filter { selected.contains($0.id) }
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

    /// Collects every usable piece of text from the shared items: the share
    /// sheet's attributed text, plain-text attachments, OCR of any shared image,
    /// and — for a shared video — on-screen text plus narration. Shared URLs are
    /// NOT fed to the model as raw strings (a bare link has no movie signal and
    /// invites hallucination); instead their link-preview metadata is fetched,
    /// which is where Threads/X/Instagram put the post's caption. Sections are
    /// labeled so the model knows what it's reading.
    private func gatherSharedText() async -> String {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return "" }

        var captions: [String] = []
        var media: [String] = []
        var urls: [URL] = []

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
                        let text = await VideoAnalyzer().analyze(url: videoURL)
                        if !text.isEmpty { media.append(text) }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await loadImage(from: provider),
                       let text = await recognizeText(in: image) {
                        media.append(text)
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
        // page's OpenGraph tags. Fetch it (first couple of links is plenty).
        var previews: [String] = []
        if !urls.isEmpty {
            phase = .analyzing
            let fetcher = LinkMetadataFetcher()
            for url in urls.prefix(2) {
                if let preview = await fetcher.previewText(for: url) {
                    previews.append(preview)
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
        return sections.joined(separator: "\n\n")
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
        case .saving:
            StatusView(systemImage: "square.and.arrow.down", title: "Saving…", spinner: true)
        case .done(let count):
            SavedSuccessView(count: count)
        case .empty:
            StatusView(
                systemImage: "film",
                title: "No movies found",
                subtitle: "We couldn't spot any movies or shows in that post."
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
