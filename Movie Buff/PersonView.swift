import SwiftUI

struct PersonView: View {
    let person: PersonSummary

    enum MediaFilter: String, CaseIterable, Identifiable {
        case all, movies, tv
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "All"
            case .movies: return "Movies"
            case .tv: return "TV"
            }
        }
    }

    @State private var credits: [PersonMovieCredit] = []
    @State private var filter: MediaFilter = .all
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let service = PeopleService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    private var filteredCredits: [PersonMovieCredit] {
        switch filter {
        case .all: return credits
        case .movies: return credits.filter { !$0.isTV }
        case .tv: return credits.filter { $0.isTV }
        }
    }

    private var availableFilters: [MediaFilter] {
        // Only show TV as an option if the person actually has TV credits, and
        // same for movies. Keeps the picker from suggesting empty tabs.
        let hasTV = credits.contains(where: { $0.isTV })
        let hasMovies = credits.contains(where: { !$0.isTV })
        if hasTV && hasMovies { return MediaFilter.allCases }
        return [.all]
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if isLoading && credits.isEmpty {
                        ProgressView().tint(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(Theme.textSecondary)
                            .font(.footnote)
                            .padding(.horizontal)
                    } else if credits.isEmpty {
                        Text("No films found.")
                            .foregroundStyle(Theme.textSecondary)
                            .font(.footnote)
                            .padding(.horizontal)
                    } else {
                        HStack {
                            Text("Filmography")
                                .font(.sectionTitle)
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("\(filteredCredits.count)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Theme.fill, in: Capsule())
                        }
                        .padding(.horizontal)

                        if availableFilters.count > 1 {
                            Picker("Type", selection: $filter) {
                                ForEach(availableFilters) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .padding(.horizontal)
                        }

                        if filteredCredits.isEmpty {
                            Text("No \(filter.label.lowercased()) credits.")
                                .font(.footnote)
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal)
                                .padding(.top, 12)
                        } else {
                            LazyVGrid(columns: columns, spacing: 18) {
                                ForEach(filteredCredits) { credit in
                                    NavigationLink(value: credit.summary) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ZStack(alignment: .topLeading) {
                                                MoviePosterCard(movie: credit.summary)
                                                if credit.isTV {
                                                    Text("TV")
                                                        .font(.caption2.weight(.bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Theme.gold, in: Capsule())
                                                        .foregroundStyle(Theme.onAccent)
                                                        .padding(6)
                                                }
                                            }
                                            if let role = credit.character ?? credit.job, !role.isEmpty {
                                                Text(role)
                                                    .font(.caption2)
                                                    .foregroundStyle(Theme.textSecondary)
                                                    .lineLimit(1)
                                                    .padding(.horizontal, 2)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .posterAppear()
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        .navigationTitle(person.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // NOTE: deliberately no navigationDestination(for: MovieSummary.self) here.
        // PersonView is always a pushed destination, and every stack that can push
        // it registers MovieSummary once at its root — re-registering the same
        // type at this depth corrupts navigation on iOS 26.
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 16) {
            CachedAsyncImage(url: person.profileImageURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    ZStack {
                        Theme.surface
                        Image(systemName: "person.fill")
                            .font(.title)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(Circle())
            .overlay(Circle().stroke(Theme.gold.opacity(0.4), lineWidth: 1))
            .shadow(color: Theme.gold.opacity(0.2), radius: 10, y: 4)

            VStack(alignment: .leading, spacing: 6) {
                Text(person.name)
                    .font(.title2.bold())
                    .foregroundStyle(Theme.textPrimary)
                if let knownFor = person.knownFor, !knownFor.isEmpty {
                    Text(knownFor)
                        .font(.footnote)
                        .foregroundStyle(Theme.gold.opacity(0.85))
                }
            }
            Spacer()
        }
        .padding(.horizontal)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            credits = try await service.filmography(tmdbID: person.tmdbID)
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }
}

/// Compact row used in the "People" segment of search results.
struct PersonRow: View {
    let person: PersonSummary

    var body: some View {
        HStack(spacing: 14) {
            CachedAsyncImage(url: person.profileImageURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    ZStack {
                        Theme.surface
                        Image(systemName: "person.fill")
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            .overlay(Circle().stroke(Theme.divider, lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                Text(person.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let knownFor = person.knownFor, !knownFor.isEmpty {
                    Text(knownFor)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
        }
        .flatListRow(inset: 68)
    }
}
