import AppIntents
import CoreSpotlight
import Foundation

// MARK: - Shared plumbing

/// Intents can run before the app UI (and `AuthStore`) exists, so they restore
/// the bearer token straight from the keychain before touching the API.
enum IntentAuth {
    static func ensureSignedIn() async throws {
        if await APIClient.shared.currentAuthToken() != nil { return }
        guard let token = KeychainHelper.read(key: "auth_token") else {
            throw MovieBuffIntentError.notSignedIn
        }
        await APIClient.shared.setAuthToken(token)
    }
}

enum MovieBuffIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notSignedIn
    case notFound(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notSignedIn:
            return "You'll need to sign in to Movie Buff first."
        case .notFound(let query):
            return "Couldn't find “\(query)” on Movie Buff."
        }
    }
}

// MARK: - Add to watchlist

struct AddToWatchlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Watchlist"
    static let description = IntentDescription(
        "Searches Movie Buff and saves the best match to your watchlist.",
        categoryName: "Watchlist"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Movie or Show", requestValueDialog: "What do you want to watch?")
    var movieTitle: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$movieTitle) to my watchlist")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentAuth.ensureSignedIn()
        guard let match = try await Self.searchTopMatch(movieTitle) else {
            throw MovieBuffIntentError.notFound(movieTitle)
        }
        try await Self.save(match)
        let yearSuffix = match.year.map { " (\($0))" } ?? ""
        return .result(dialog: "Added \(match.title)\(yearSuffix) to your watchlist.")
    }

    // Services are main-actor isolated; `perform()` is not, so hop for the calls.
    @MainActor
    private static func searchTopMatch(_ query: String) async throws -> MovieSummary? {
        try await MovieService().search(query: query).search?.first
    }

    @MainActor
    private static func save(_ match: MovieSummary) async throws {
        try await MovieService().save(SaveMovieRequest(
            imdbID: match.imdbID,
            title: match.title,
            year: match.year,
            posterURL: match.poster == "N/A" ? nil : match.poster
        ))
    }
}

// MARK: - Open a movie

struct OpenMovieIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Movie"
    static let description = IntentDescription(
        "Finds a movie or show and opens it in Movie Buff.",
        categoryName: "Browse"
    )
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Movie or Show", requestValueDialog: "Which movie or show?")
    var movieTitle: String

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$movieTitle) in Movie Buff")
    }

    func perform() async throws -> some IntentResult & OpensIntent {
        try await IntentAuth.ensureSignedIn()
        guard let match = try await Self.searchTopMatch(movieTitle),
              let url = URL(string: "moviebuff://movie/\(match.imdbID)") else {
            throw MovieBuffIntentError.notFound(movieTitle)
        }
        return .result(opensIntent: OpenURLIntent(url))
    }

    @MainActor
    private static func searchTopMatch(_ query: String) async throws -> MovieSummary? {
        try await MovieService().search(query: query).search?.first
    }
}

// MARK: - App Shortcuts (Siri / Spotlight)

struct MovieBuffShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddToWatchlistIntent(),
            phrases: [
                "Add a movie to my \(.applicationName) watchlist",
                "Add to my \(.applicationName) watchlist",
                "Save a movie in \(.applicationName)"
            ],
            shortTitle: "Add to Watchlist",
            systemImageName: "bookmark.fill"
        )
        AppShortcut(
            intent: OpenMovieIntent(),
            phrases: [
                "Open a movie in \(.applicationName)",
                "Find a movie in \(.applicationName)",
                "Look up a movie in \(.applicationName)"
            ],
            shortTitle: "Open Movie",
            systemImageName: "film"
        )
    }
}

// MARK: - Spotlight indexing

/// Mirrors the user's watchlist into Spotlight so saved movies show up in
/// system search; tapping a result deep-links to the detail screen.
enum SpotlightIndexer {
    static let domain = "saved-movies"

    static func update(with movies: [SavedMovie]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let items = movies.map { movie in
            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            attributes.title = movie.title
            attributes.contentDescription = [movie.year, "On your Movie Buff watchlist"]
                .compactMap { $0 }
                .joined(separator: " · ")
            attributes.keywords = ["movie", "show", "watchlist"]
            return CSSearchableItem(
                uniqueIdentifier: movie.imdbID,
                domainIdentifier: domain,
                attributeSet: attributes
            )
        }
        let index = CSSearchableIndex.default()
        // Replace the whole domain: deletions are cheap and this keeps Spotlight
        // exactly in sync with the server-side list.
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            guard !items.isEmpty else { return }
            index.indexSearchableItems(items)
        }
    }
}
