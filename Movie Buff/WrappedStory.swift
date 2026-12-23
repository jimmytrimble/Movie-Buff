import SwiftUI

// MARK: - Poster prefetch

/// Downloads poster images up-front so the story (and the shareable card render,
/// where AsyncImage can't load) can show real artwork.
@MainActor
@Observable
final class WrappedPosterLoader {
    private(set) var images: [String: Data] = [:]

    func load(_ titles: [WrappedTitleDTO]) async {
        let missing = titles.filter { images[$0.imdbID] == nil && $0.posterURL != nil }
        guard !missing.isEmpty else { return }
        let fetched: [(String, Data)] = await withTaskGroup(of: (String, Data?).self) { group in
            for title in missing {
                guard let url = title.posterURL else { continue }
                let id = title.imdbID
                group.addTask {
                    let data = try? await URLSession.shared.data(from: url).0
                    return (id, data)
                }
            }
            var out: [(String, Data)] = []
            for await (id, data) in group {
                if let data { out.append((id, data)) }
            }
            return out
        }
        for (id, data) in fetched { images[id] = data }
    }
}

// MARK: - Story pages

/// One slide of the Wrapped story. Built from whatever data the year actually has,
/// so thin years just get a shorter story.
private enum WrappedPage: Identifiable {
    case intro
    case totalWatched
    case topGenre(String)
    case busiestMonth(name: String, count: Int)
    case firstWatch(WrappedTitleDTO)
    case verdicts(up: Int, down: Int)
    case finale

    var id: String {
        switch self {
        case .intro: return "intro"
        case .totalWatched: return "total"
        case .topGenre: return "genre"
        case .busiestMonth: return "month"
        case .firstWatch: return "first"
        case .verdicts: return "verdicts"
        case .finale: return "finale"
        }
    }

    static func build(from wrapped: WrappedDTO) -> [WrappedPage] {
        var pages: [WrappedPage] = [.intro, .totalWatched]
        if let genre = wrapped.topGenre { pages.append(.topGenre(genre)) }
        if let month = wrapped.busiestMonth, wrapped.busiestMonthCount > 1 {
            pages.append(.busiestMonth(name: month, count: wrapped.busiestMonthCount))
        }
        if let first = wrapped.firstWatch { pages.append(.firstWatch(first)) }
        if wrapped.thumbsUp + wrapped.thumbsDown > 0 {
            pages.append(.verdicts(up: wrapped.thumbsUp, down: wrapped.thumbsDown))
        }
        pages.append(.finale)
        return pages
    }

    /// Each slide gets its own backdrop mood, like Wrapped's color chapters.
    var palette: [Color] {
        switch self {
        case .intro:        return [Color(red: 0.16, green: 0.05, blue: 0.22), Color(red: 0.04, green: 0.02, blue: 0.08)]
        case .totalWatched: return [Color(red: 0.25, green: 0.12, blue: 0.02), Color(red: 0.07, green: 0.03, blue: 0.01)]
        case .topGenre:     return [Color(red: 0.02, green: 0.16, blue: 0.16), Color(red: 0.01, green: 0.05, blue: 0.07)]
        case .busiestMonth: return [Color(red: 0.20, green: 0.03, blue: 0.10), Color(red: 0.06, green: 0.01, blue: 0.04)]
        case .firstWatch:   return [Color(red: 0.04, green: 0.10, blue: 0.24), Color(red: 0.01, green: 0.03, blue: 0.09)]
        case .verdicts:     return [Color(red: 0.18, green: 0.14, blue: 0.02), Color(red: 0.05, green: 0.04, blue: 0.01)]
        case .finale:       return [Color(red: 0.12, green: 0.09, blue: 0.02), Color(red: 0.03, green: 0.02, blue: 0.01)]
        }
    }
}

// MARK: - Story container

/// Spotify-Wrapped-style full-screen story: tap to advance, hold to pause,
/// segmented progress up top, one animated reveal per slide.
struct WrappedStoryView: View {
    let wrapped: WrappedDTO
    let displayName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var loader = WrappedPosterLoader()
    @State private var pages: [WrappedPage] = []
    @State private var index = 0
    @State private var pageProgress: Double = 0
    @State private var isHolding = false

    /// Seconds each slide stays before auto-advancing.
    private let slideDuration: Double = 6

    var body: some View {
        ZStack {
            backdrop
            if pages.indices.contains(index) {
                WrappedPageView(
                    page: pages[index],
                    wrapped: wrapped,
                    displayName: displayName,
                    loader: loader,
                    reduceMotion: reduceMotion,
                    onDone: { dismiss() }
                )
                .id(pages[index].id)
                .transition(reduceMotion
                            ? .opacity
                            : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.04)),
                                          removal: .opacity))
            }
            tapZones
            overlayChrome
        }
        .statusBarHidden()
        .onAppear { pages = WrappedPage.build(from: wrapped) }
        .task { await loader.load(wrapped.posterWall + [wrapped.firstWatch].compactMap { $0 }) }
        .task(id: index) { await runTimer() }
    }

    // MARK: Backdrop

    private var backdrop: some View {
        let colors = pages.indices.contains(index) ? pages[index].palette : [.black, .black]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(
                // A soft gold bloom that keeps the brand present on every slide.
                RadialGradient(colors: [Theme.gold.opacity(0.16), .clear],
                               center: .topTrailing, startRadius: 10, endRadius: 420)
            )
            .animation(.easeInOut(duration: 0.6), value: index)
            .ignoresSafeArea()
    }

    // MARK: Chrome (progress + close)

    private var overlayChrome: some View {
        VStack {
            HStack(spacing: 4) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { i, _ in
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Color.white)
                                .frame(width: geo.size.width * segmentFill(i))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(10)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .padding(.trailing, 14)
                .padding(.top, 6)
            }
            Spacer()
        }
    }

    private func segmentFill(_ i: Int) -> CGFloat {
        if i < index { return 1 }
        if i > index { return 0 }
        return CGFloat(pageProgress)
    }

    // MARK: Interaction

    private var tapZones: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture { go(-1) }
                .frame(width: 110)
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture { go(1) }
        }
        .ignoresSafeArea()
        // Hold anywhere to pause, like a story.
        .onLongPressGesture(minimumDuration: 0.2, pressing: { pressing in
            isHolding = pressing
        }, perform: {})
    }

    private func go(_ delta: Int) {
        let next = index + delta
        if next >= pages.count {
            dismiss()
            return
        }
        guard next >= 0 else {
            pageProgress = 0
            return
        }
        Haptics.light()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.85)) {
            index = next
        }
        pageProgress = 0
    }

    /// Drives both the auto-advance and the progress bar; pauses while holding.
    private func runTimer() async {
        pageProgress = 0
        let tick: Double = 0.05
        var elapsed: Double = 0
        while !Task.isCancelled && elapsed < slideDuration {
            try? await Task.sleep(for: .seconds(tick))
            if Task.isCancelled { return }
            if !isHolding {
                elapsed += tick
                pageProgress = min(1, elapsed / slideDuration)
            }
        }
        if !Task.isCancelled { go(1) }
    }
}

// MARK: - Individual slides

private struct WrappedPageView: View {
    let page: WrappedPage
    let wrapped: WrappedDTO
    let displayName: String
    let loader: WrappedPosterLoader
    let reduceMotion: Bool
    let onDone: () -> Void

    /// Staged reveal flags, flipped on appear with springs.
    @State private var revealed = false
    @State private var counted = 0
    #if canImport(UIKit)
    /// The finale's 3×-scale share card, rendered once on appear (not per tick).
    @State private var shareImage: UIImage?
    #endif

    var body: some View {
        VStack {
            Spacer()
            content
            Spacer()
        }
        .padding(.horizontal, 28)
        .onAppear { reveal() }
    }

    private func reveal() {
        if reduceMotion {
            revealed = true
            counted = wrapped.totalWatched
            return
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.75).delay(0.15)) {
            revealed = true
        }
        if case .totalWatched = page {
            // Count-up: step the number so .numericText rolls the digits.
            Task { @MainActor in
                let total = wrapped.totalWatched
                let steps = min(total, 30)
                guard steps > 0 else { return }
                for step in 1...steps {
                    try? await Task.sleep(for: .milliseconds(1100 / UInt64(steps)))
                    withAnimation(.easeOut(duration: 0.1)) {
                        counted = total * step / steps
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .intro: intro
        case .totalWatched: totalWatched
        case .topGenre(let genre): topGenre(genre)
        case .busiestMonth(let name, let count): busiestMonth(name, count)
        case .firstWatch(let title): firstWatch(title)
        case .verdicts(let up, let down): verdicts(up, down)
        case .finale: finale
        }
    }

    // MARK: Slides

    private var intro: some View {
        VStack(spacing: 18) {
            FloatingPosterCloud(titles: wrapped.posterWall, loader: loader, animated: !reduceMotion)
                .frame(height: 240)
            Text("\(String(wrapped.year)) WRAPPED")
                .font(.caption.weight(.black)).tracking(4)
                .foregroundStyle(Theme.gold)
            Text("Your year at the movies, \(displayName).")
                .font(.system(size: 34, weight: .black))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text("Tap to play it back →")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
        }
        .opacity(revealed ? 1 : 0)
        .offset(y: revealed ? 0 : 24)
    }

    private var totalWatched: some View {
        VStack(spacing: 10) {
            Text("You watched")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text("\(counted)")
                .font(.system(size: 120, weight: .black, design: .rounded))
                .foregroundStyle(Theme.gold)
                .contentTransition(.numericText(value: Double(counted)))
                .minimumScaleFactor(0.5)
            Text(wrapped.totalWatched == 1 ? "movie or show this year" : "movies & shows this year")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            if wrapped.totalSaved > 0 {
                Text("…and saved \(wrapped.totalSaved) more for later.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 6)
            }
        }
        .opacity(revealed ? 1 : 0)
        .scaleEffect(revealed ? 1 : 0.8)
    }

    private func topGenre(_ genre: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "theatermasks.fill")
                .font(.system(size: 54))
                .foregroundStyle(Theme.gold)
                .rotationEffect(.degrees(revealed ? 0 : -14))
            Text("One genre kept pulling you back")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(genre)
                .font(.system(size: 56, weight: .black))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.5)
                .lineLimit(2)
            Text("was your \(String(wrapped.year)) signature.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
        }
        .opacity(revealed ? 1 : 0)
        .offset(y: revealed ? 0 : 30)
    }

    private func busiestMonth(_ name: String, _ count: Int) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar")
                .font(.system(size: 50))
                .foregroundStyle(Theme.gold)
            Text("Your biggest month was")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(name)
                .font(.system(size: 60, weight: .black))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text("\(count) watches. The couch never stood a chance.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
        }
        .opacity(revealed ? 1 : 0)
        .scaleEffect(revealed ? 1 : 0.85)
    }

    private func firstWatch(_ title: WrappedTitleDTO) -> some View {
        VStack(spacing: 16) {
            Text("It all started with")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            WrappedPosterImage(title: title, loader: loader)
                .frame(width: 180, height: 264)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: Theme.gold.opacity(0.5), radius: revealed ? 26 : 4)
                .rotation3DEffect(.degrees(revealed ? 0 : 35), axis: (x: 0, y: 1, z: 0))
            Text(title.title)
                .font(.title2.weight(.black))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            if let date = title.date {
                Text(date.formatted(.dateTime.month(.wide).day()))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .opacity(revealed ? 1 : 0)
    }

    private func verdicts(_ up: Int, _ down: Int) -> some View {
        VStack(spacing: 20) {
            Text("You called it like you saw it")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 26) {
                verdictTile(count: up, symbol: "hand.thumbsup.fill", label: "loved", tint: Theme.gold)
                    .offset(y: revealed ? 0 : 40)
                verdictTile(count: down, symbol: "hand.thumbsdown.fill", label: "passed", tint: .white.opacity(0.65))
                    .offset(y: revealed ? 0 : 70)
            }
            Text("trailer verdicts in \(String(wrapped.year))")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
        }
        .opacity(revealed ? 1 : 0)
    }

    private func verdictTile(count: Int, symbol: String, label: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(tint)
            Text("\(count)").font(.system(size: 44, weight: .black, design: .rounded)).foregroundStyle(.white)
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(width: 120)
        .padding(.vertical, 18)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
    }

    private var finale: some View {
        VStack(spacing: 16) {
            ScrollView(showsIndicators: false) {
                WrappedShareCard(wrapped: wrapped, displayName: displayName,
                                 posterImages: loader.images)
                    .padding(.top, 54)
            }
            .scaleEffect(revealed ? 1 : 0.9)
            shareLink
        }
        .opacity(revealed ? 1 : 0)
        .padding(.bottom, 18)
        #if canImport(UIKit)
        // Render the share image once (and again as late posters arrive) —
        // doing it in a computed property re-rendered the full card at 3× scale
        // on every 50 ms tick of the story's progress timer.
        .onAppear { shareImage = renderShareImage() }
        .onChange(of: loader.images.count) { _, _ in shareImage = renderShareImage() }
        #endif
    }

    @MainActor
    private var shareLink: some View {
        #if canImport(UIKit)
        if let image = shareImage {
            return AnyView(ShareLink(
                item: Image(uiImage: image),
                preview: SharePreview("My \(String(wrapped.year)) in movies", image: Image(uiImage: image))
            ) {
                Label("Share your Wrapped", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.onAccent)
            })
        }
        #endif
        return AnyView(EmptyView())
    }

    #if canImport(UIKit)
    @MainActor
    private func renderShareImage() -> UIImage? {
        let renderer = ImageRenderer(
            content: WrappedShareCard(wrapped: wrapped, displayName: displayName,
                                      posterImages: loader.images)
                .frame(width: 360)
                .padding(12)
                .background(Color(red: 0.03, green: 0.02, blue: 0.01))
        )
        renderer.scale = 3
        return renderer.uiImage
    }
    #endif
}

// MARK: - Shared poster helpers

/// Poster from the prefetch cache, falling back to AsyncImage, then a placeholder.
struct WrappedPosterImage: View {
    let title: WrappedTitleDTO
    let loader: WrappedPosterLoader

    var body: some View {
        if let data = loader.images[title.imdbID], let image = platformImage(from: data) {
            image.resizable().scaledToFill()
        } else {
            CachedAsyncImage(url: title.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.1))
                    .overlay(Image(systemName: "film").foregroundStyle(.white.opacity(0.3)))
            }
        }
    }
}

/// Scattered, gently drifting posters for the intro slide.
private struct FloatingPosterCloud: View {
    let titles: [WrappedTitleDTO]
    let loader: WrappedPosterLoader
    let animated: Bool

    @State private var drift = false

    /// Hand-placed scatter (x offset, y offset, rotation, size) for up to 5 posters.
    private static let slots: [(x: CGFloat, y: CGFloat, deg: Double, w: CGFloat)] = [
        (-95, -30, -12, 86), (90, -52, 9, 74), (0, 24, -3, 104), (-70, 92, 7, 68), (96, 72, -8, 80),
    ]

    var body: some View {
        ZStack {
            ForEach(Array(titles.suffix(5).enumerated()), id: \.element.id) { i, title in
                let slot = Self.slots[i % Self.slots.count]
                WrappedPosterImage(title: title, loader: loader)
                    .frame(width: slot.w, height: slot.w * 1.46)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
                    .rotationEffect(.degrees(slot.deg + (drift ? 2.5 : -2.5)))
                    .offset(x: slot.x, y: slot.y + (drift ? (i.isMultiple(of: 2) ? -7 : 7) : 0))
                    .animation(
                        animated
                            ? .easeInOut(duration: 3.4 + Double(i) * 0.35).repeatForever(autoreverses: true)
                            : nil,
                        value: drift
                    )
            }
        }
        .onAppear { if animated { drift = true } }
    }
}
