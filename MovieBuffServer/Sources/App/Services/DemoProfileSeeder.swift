import Vapor
import Fluent

/// Seeds a roster of fully fleshed-out demo accounts — display handle, real
/// name, bio, interests, streaming services, a stock avatar, saved titles with
/// real posters, and a few "loved" ratings — so friends lists and profiles look
/// alive before launch. Also runs a background loop that auto-accepts friend
/// requests sent to demo users, so adding one actually produces a friend.
///
/// Idempotent: users are keyed by email (falling back to display handle so
/// hand-made accounts like the original "NoirNina" get upgraded in place), and
/// profile fields are only filled when blank — nothing a human typed is
/// clobbered. Saved titles/ratings are only inserted when missing.
///
/// Disable entirely with `SEED_DEMO_USERS=false`. Posters resolve via OMDb when
/// `OMDB_API_KEY` is set (a one-time ~80 lookups), avatars via pravatar.cc.
enum DemoProfileSeeder {
    private struct TaskKey: StorageKey {
        typealias Value = Task<Void, Never>
    }

    static func start(_ app: Application) {
        guard Environment.get("SEED_DEMO_USERS")?.lowercased() != "false" else {
            app.logger.info("Demo profiles disabled (SEED_DEMO_USERS=false).")
            return
        }
        guard app.storage[TaskKey.self] == nil else { return }
        let task = Task {
            await seedAll(app)
            while !Task.isCancelled {
                await acceptPendingRequests(app)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        app.storage[TaskKey.self] = task
        app.lifecycle.use(Shutdown())
    }

    private struct Shutdown: LifecycleHandler {
        func shutdown(_ app: Application) {
            app.storage[TaskKey.self]?.cancel()
        }
    }

    // MARK: - Roster

    struct SeedTitle {
        let imdbID: String
        let title: String
        let year: String
    }

    struct Persona {
        let handle: String
        let fullName: String
        let email: String
        let bio: String
        let interests: [String]
        let services: [String]
        /// pravatar.cc portrait index (1–70), stable per persona.
        let avatarIndex: Int
        let saved: [SeedTitle]
        /// Subset of `saved` imdbIDs rated thumbs-up (feeds Taste Match).
        let loved: [String]
    }

    // Common titles (shared across personas where tastes overlap).
    private static let se7en        = SeedTitle(imdbID: "tt0114369", title: "Se7en", year: "1995")
    private static let goneGirl     = SeedTitle(imdbID: "tt2267998", title: "Gone Girl", year: "2014")
    private static let lambs        = SeedTitle(imdbID: "tt0102926", title: "The Silence of the Lambs", year: "1991")
    private static let psycho       = SeedTitle(imdbID: "tt0054215", title: "Psycho", year: "1960")
    private static let rearWindow   = SeedTitle(imdbID: "tt0047396", title: "Rear Window", year: "1954")
    private static let knivesOut    = SeedTitle(imdbID: "tt8946378", title: "Knives Out", year: "2019")
    private static let parasite     = SeedTitle(imdbID: "tt6751668", title: "Parasite", year: "2019")
    private static let fightClub    = SeedTitle(imdbID: "tt0137523", title: "Fight Club", year: "1999")
    private static let laLaLand     = SeedTitle(imdbID: "tt3783958", title: "La La Land", year: "2016")
    private static let notebook     = SeedTitle(imdbID: "tt0332280", title: "The Notebook", year: "2004")
    private static let crazyRich    = SeedTitle(imdbID: "tt3104988", title: "Crazy Rich Asians", year: "2018")
    private static let tenThings    = SeedTitle(imdbID: "tt0147800", title: "10 Things I Hate About You", year: "1999")
    private static let barbie       = SeedTitle(imdbID: "tt1517268", title: "Barbie", year: "2023")
    private static let bridesmaids  = SeedTitle(imdbID: "tt1478338", title: "Bridesmaids", year: "2011")
    private static let princessBride = SeedTitle(imdbID: "tt0093779", title: "The Princess Bride", year: "1987")
    private static let titanic      = SeedTitle(imdbID: "tt0120338", title: "Titanic", year: "1997")
    private static let interstellar = SeedTitle(imdbID: "tt0816692", title: "Interstellar", year: "2014")
    private static let dune         = SeedTitle(imdbID: "tt1160419", title: "Dune: Part One", year: "2021")
    private static let bladeRunner  = SeedTitle(imdbID: "tt1856101", title: "Blade Runner 2049", year: "2017")
    private static let arrival      = SeedTitle(imdbID: "tt2543164", title: "Arrival", year: "2016")
    private static let matrix       = SeedTitle(imdbID: "tt0133093", title: "The Matrix", year: "1999")
    private static let inception    = SeedTitle(imdbID: "tt1375666", title: "Inception", year: "2010")
    private static let eeaao        = SeedTitle(imdbID: "tt6710474", title: "Everything Everywhere All at Once", year: "2022")
    private static let alien        = SeedTitle(imdbID: "tt0078748", title: "Alien", year: "1979")
    private static let ladyBird     = SeedTitle(imdbID: "tt4925292", title: "Lady Bird", year: "2017")
    private static let moonlight    = SeedTitle(imdbID: "tt4975722", title: "Moonlight", year: "2016")
    private static let whiplash     = SeedTitle(imdbID: "tt2582802", title: "Whiplash", year: "2014")
    private static let budapest     = SeedTitle(imdbID: "tt2278388", title: "The Grand Budapest Hotel", year: "2014")
    private static let casablanca   = SeedTitle(imdbID: "tt0034583", title: "Casablanca", year: "1942")
    private static let angryMen     = SeedTitle(imdbID: "tt0050083", title: "12 Angry Men", year: "1957")
    private static let endgame      = SeedTitle(imdbID: "tt4154796", title: "Avengers: Endgame", year: "2019")
    private static let ironMan      = SeedTitle(imdbID: "tt0371746", title: "Iron Man", year: "2008")
    private static let gotg         = SeedTitle(imdbID: "tt2015381", title: "Guardians of the Galaxy", year: "2014")
    private static let spiderVerse  = SeedTitle(imdbID: "tt4633694", title: "Spider-Man: Into the Spider-Verse", year: "2018")
    private static let darkKnight   = SeedTitle(imdbID: "tt0468569", title: "The Dark Knight", year: "2008")
    private static let johnWick     = SeedTitle(imdbID: "tt2911666", title: "John Wick", year: "2014")
    private static let madMax       = SeedTitle(imdbID: "tt1392190", title: "Mad Max: Fury Road", year: "2015")
    private static let hereditary   = SeedTitle(imdbID: "tt7784604", title: "Hereditary", year: "2018")
    private static let getOut       = SeedTitle(imdbID: "tt5052448", title: "Get Out", year: "2017")
    private static let conjuring    = SeedTitle(imdbID: "tt1457767", title: "The Conjuring", year: "2013")
    private static let midsommar    = SeedTitle(imdbID: "tt8772262", title: "Midsommar", year: "2019")
    private static let quietPlace   = SeedTitle(imdbID: "tt6644200", title: "A Quiet Place", year: "2018")
    private static let theThing     = SeedTitle(imdbID: "tt0084787", title: "The Thing", year: "1982")
    private static let scream       = SeedTitle(imdbID: "tt0117571", title: "Scream", year: "1996")
    private static let spiritedAway = SeedTitle(imdbID: "tt0245429", title: "Spirited Away", year: "2001")
    private static let yourName     = SeedTitle(imdbID: "tt5311514", title: "Your Name.", year: "2016")
    private static let akira        = SeedTitle(imdbID: "tt0094625", title: "Akira", year: "1988")
    private static let mononoke     = SeedTitle(imdbID: "tt0119698", title: "Princess Mononoke", year: "1997")
    private static let howls        = SeedTitle(imdbID: "tt0347149", title: "Howl's Moving Castle", year: "2004")
    private static let fellowship   = SeedTitle(imdbID: "tt0120737", title: "The Lord of the Rings: The Fellowship of the Ring", year: "2001")
    private static let godfather    = SeedTitle(imdbID: "tt0068646", title: "The Godfather", year: "1972")
    private static let shawshank    = SeedTitle(imdbID: "tt0111161", title: "The Shawshank Redemption", year: "1994")
    private static let pulpFiction  = SeedTitle(imdbID: "tt0110912", title: "Pulp Fiction", year: "1994")

    static let personas: [Persona] = [
        Persona(
            handle: "NoirNina", fullName: "Nina Okafor", email: "nina@demo.moviebuff.app",
            bio: "Rainy nights, black coffee, and a detective who's seen too much. If it has a twist, I've already guessed it (don't test me).",
            interests: ["Thriller", "Classics", "Horror"],
            services: ["Netflix", "Max", "Criterion Channel"],
            avatarIndex: 47,
            saved: [se7en, goneGirl, lambs, psycho, rearWindow, knivesOut, parasite, fightClub],
            loved: ["tt0114369", "tt6751668", "tt0047396"]
        ),
        Persona(
            handle: "BingeBella", fullName: "Isabella Marsh", email: "bella@demo.moviebuff.app",
            bio: "Professional third-act crier 😭 Rom-coms, feel-goods, and anything with a grand airport chase. One more episode is a lifestyle.",
            interests: ["Rom-Coms", "Romance", "Comedy"],
            services: ["Netflix", "Hulu", "Prime Video"],
            avatarIndex: 45,
            saved: [laLaLand, notebook, crazyRich, tenThings, barbie, bridesmaids, princessBride, titanic],
            loved: ["tt3104988", "tt3783958", "tt0147800"]
        ),
        Persona(
            handle: "ReelRaj", fullName: "Raj Patel", email: "raj@demo.moviebuff.app",
            bio: "Sci-fi evangelist. I will explain the Blade Runner timeline unprompted. Watches space movies for the vibes AND the physics complaints.",
            interests: ["Sci-Fi", "Action", "Thriller"],
            services: ["Disney+", "Netflix", "Apple TV+"],
            avatarIndex: 12,
            saved: [interstellar, dune, bladeRunner, arrival, matrix, inception, eeaao, alien],
            loved: ["tt0816692", "tt2543164", "tt1160419"]
        ),
        Persona(
            handle: "CineSofia", fullName: "Sofia Reyes", email: "sofia@demo.moviebuff.app",
            bio: "Indie theaters > everything. Letter-grade snob, A24 completionist, will drive 40 minutes for a 35mm screening.",
            interests: ["Indie", "Documentary", "Classics"],
            services: ["MUBI", "Criterion Channel", "Max"],
            avatarIndex: 32,
            saved: [ladyBird, moonlight, whiplash, eeaao, budapest, casablanca, angryMen, parasite],
            loved: ["tt4975722", "tt2582802", "tt4925292"]
        ),
        Persona(
            handle: "MarvelMarcus", fullName: "Marcus Lee", email: "marcus@demo.moviebuff.app",
            bio: "Saw Endgame opening night three times. Ranking superhero movies is my cardio. Yes, I stay for every post-credit scene.",
            interests: ["Marvel", "Action", "Sci-Fi"],
            services: ["Disney+", "Prime Video", "Peacock"],
            avatarIndex: 59,
            saved: [endgame, ironMan, gotg, spiderVerse, darkKnight, johnWick, madMax, fellowship],
            loved: ["tt4633694", "tt4154796", "tt0468569"]
        ),
        Persona(
            handle: "HorrorHolly", fullName: "Holly Nguyen", email: "holly@demo.moviebuff.app",
            bio: "Lights off, volume up. Horror is comfort food — the scarier the better. My watchlist is a haunted house and you're invited.",
            interests: ["Horror", "Thriller"],
            services: ["Shudder", "AMC+", "Netflix", "Tubi"],
            avatarIndex: 44,
            saved: [hereditary, getOut, conjuring, midsommar, quietPlace, theThing, scream, psycho],
            loved: ["tt5052448", "tt7784604", "tt0084787"]
        ),
        Persona(
            handle: "AnimeAndre", fullName: "André Dubois", email: "andre@demo.moviebuff.app",
            bio: "Ghibli raised me, Akira changed me. Sub over dub (fight me kindly). Currently rewatching everything Miyazaki ever touched.",
            interests: ["Anime", "Fantasy", "Sci-Fi"],
            services: ["Crunchyroll", "Netflix", "Hulu"],
            avatarIndex: 14,
            saved: [spiritedAway, yourName, akira, mononoke, howls, spiderVerse, matrix, fellowship],
            loved: ["tt0245429", "tt5311514", "tt0094625"]
        ),
        Persona(
            handle: "ClassicCleo", fullName: "Cleo Bennett", email: "cleo@demo.moviebuff.app",
            bio: "They really don't make 'em like they used to. Golden-age Hollywood, crackling dialogue, and a weakness for a good trench coat.",
            interests: ["Classics", "Romance", "Documentary"],
            services: ["Criterion Channel", "MUBI", "Pluto TV"],
            avatarIndex: 20,
            saved: [casablanca, angryMen, rearWindow, psycho, godfather, shawshank, pulpFiction, princessBride],
            loved: ["tt0034583", "tt0068646", "tt0050083"]
        ),
    ]

    // MARK: - Filler profiles (for pre-existing accounts outside the roster)

    /// Profile material assigned to accounts that already exist in the database
    /// but aren't part of the demo roster (hand-made test users). Same
    /// fill-blanks-only rules as personas; handles/emails are kept as-is.
    struct FillerProfile {
        let fullName: String
        let bio: String
        let interests: [String]
        let services: [String]
        /// pravatar.cc portrait index (1–70), distinct from the roster's.
        let avatarIndex: Int
        let saved: [SeedTitle]
        /// Subset of `saved` imdbIDs rated thumbs-up.
        let loved: [String]
    }

    static let fillers: [FillerProfile] = [
        FillerProfile(
            fullName: "Jordan Kim",
            bio: "If something explodes in the first ten minutes, I'm in. Gym playlist is 90% movie scores.",
            interests: ["Action", "Thriller"], services: ["Netflix", "Max"],
            avatarIndex: 5,
            saved: [johnWick, madMax, darkKnight, inception, matrix, endgame],
            loved: ["tt2911666", "tt1392190", "tt0468569"]
        ),
        FillerProfile(
            fullName: "Priya Shah",
            bio: "Comfort movies on repeat and proud of it. Popcorn with way too much butter.",
            interests: ["Comedy", "Rom-Coms"], services: ["Hulu", "Prime Video"],
            avatarIndex: 8,
            saved: [barbie, bridesmaids, budapest, princessBride, tenThings, laLaLand],
            loved: ["tt1478338", "tt0093779"]
        ),
        FillerProfile(
            fullName: "Diego Alvarez",
            bio: "Chasing that feeling the first Godfather watch gave me. Slow cinema apologist.",
            interests: ["Drama", "Classics"], services: ["Netflix", "Criterion Channel"],
            avatarIndex: 9,
            saved: [shawshank, godfather, pulpFiction, moonlight, whiplash, parasite],
            loved: ["tt0111161", "tt0068646", "tt2582802"]
        ),
        FillerProfile(
            fullName: "Maya Thompson",
            bio: "Watches horror through my fingers but never turns it off. Jump scares are cardio.",
            interests: ["Horror", "Thriller"], services: ["Shudder", "Netflix", "Tubi"],
            avatarIndex: 11,
            saved: [scream, quietPlace, getOut, conjuring, goneGirl, se7en],
            loved: ["tt0117571", "tt5052448"]
        ),
        FillerProfile(
            fullName: "Ethan Walker",
            bio: "Give me a spaceship and a moral dilemma. Rewatches Interstellar every launch window.",
            interests: ["Sci-Fi", "Adventure"], services: ["Apple TV+", "Disney+"],
            avatarIndex: 16,
            saved: [interstellar, arrival, dune, bladeRunner, alien, eeaao],
            loved: ["tt0816692", "tt1160419", "tt0078748"]
        ),
        FillerProfile(
            fullName: "Lena Fischer",
            bio: "Subtitles always on. Collecting the world one film at a time.",
            interests: ["Indie", "Anime", "Classics"], services: ["MUBI", "Crunchyroll"],
            avatarIndex: 22,
            saved: [parasite, spiritedAway, yourName, mononoke, casablanca, budapest],
            loved: ["tt6751668", "tt0245429"]
        ),
        FillerProfile(
            fullName: "Omar Haddad",
            bio: "Plot twists are my love language. Currently re-solving movies I've already seen.",
            interests: ["Thriller", "Mystery"], services: ["Netflix", "Peacock"],
            avatarIndex: 25,
            saved: [se7en, fightClub, knivesOut, goneGirl, lambs, darkKnight],
            loved: ["tt0137523", "tt8946378", "tt0102926"]
        ),
        FillerProfile(
            fullName: "Grace Park",
            bio: "Blanket, tea, and a movie I've seen twelve times. New releases can wait.",
            interests: ["Fantasy", "Romance", "Anime"], services: ["Netflix", "Hulu", "Crunchyroll"],
            avatarIndex: 28,
            saved: [princessBride, howls, spiritedAway, laLaLand, notebook, titanic],
            loved: ["tt0347149", "tt0093779"]
        ),
        FillerProfile(
            fullName: "Tom Becker",
            bio: "Black-and-white doesn't mean boring. Ask me about my Hitchcock ranking.",
            interests: ["Classics", "Documentary"], services: ["Criterion Channel", "Pluto TV"],
            avatarIndex: 31,
            saved: [casablanca, angryMen, rearWindow, godfather, shawshank, psycho],
            loved: ["tt0047396", "tt0050083"]
        ),
        FillerProfile(
            fullName: "Zoe Laurent",
            bio: "A24 release calendar is my actual calendar. Festival lines build character.",
            interests: ["Indie", "Horror", "Drama"], services: ["Max", "MUBI", "AMC+"],
            avatarIndex: 36,
            saved: [ladyBird, moonlight, hereditary, midsommar, eeaao, whiplash],
            loved: ["tt4925292", "tt7784604", "tt6710474"]
        ),
        FillerProfile(
            fullName: "Sam Rivera",
            bio: "Read the comic, watched the movie, bought the poster. Post-credit scene loyalist.",
            interests: ["Marvel", "Action", "Anime"], services: ["Disney+", "Crunchyroll"],
            avatarIndex: 38,
            saved: [spiderVerse, gotg, ironMan, endgame, akira, matrix],
            loved: ["tt4633694", "tt2015381", "tt0094625"]
        ),
        FillerProfile(
            fullName: "Ava Collins",
            bio: "If I didn't cry, was it even a movie? Keeps tissues next to the remote.",
            interests: ["Romance", "Drama"], services: ["Netflix", "Prime Video"],
            avatarIndex: 40,
            saved: [titanic, notebook, laLaLand, crazyRich, moonlight, arrival],
            loved: ["tt0120338", "tt0332280"]
        ),
    ]

    // MARK: - Seeding

    private static func seedAll(_ app: Application) async {
        let omdb: OMDBService? = {
            guard let key = Environment.get("OMDB_API_KEY"), !key.isEmpty else { return nil }
            return OMDBService(client: app.client, apiKey: key)
        }()
        for persona in personas {
            do {
                try await seed(persona, omdb: omdb, app: app)
            } catch {
                app.logger.warning("Demo seed failed for \(persona.handle): \(error)")
            }
        }
        app.logger.info("Demo profiles seeded (\(personas.count) personas).")
        await enrichRemainingUsers(app, omdb: omdb)
        await befriendTarget(app)
    }

    private static func seed(_ persona: Persona, omdb: OMDBService?, app: Application) async throws {
        let db = app.db

        // Key by email; fall back to handle so hand-made demo accounts upgrade in place.
        var found = try await User.query(on: db).filter(\.$email == persona.email).first()
        if found == nil {
            found = try await User.query(on: db).filter(\.$displayName == persona.handle).first()
        }
        let user: User
        if let found {
            user = found
        } else {
            // Random unguessable password — nobody signs in as a demo user.
            user = User(
                email: persona.email,
                passwordHash: try Bcrypt.hash(UUID().uuidString + UUID().uuidString),
                displayName: persona.handle
            )
        }

        // Fill blanks only; never clobber anything typed by hand.
        if user.name?.isEmpty != false { user.name = persona.fullName }
        if user.bio?.isEmpty != false { user.bio = persona.bio }
        if InterestTags.parse(user.interests).isEmpty {
            user.interests = InterestTags.serialize(persona.interests)
        }
        if InterestTags.parse(user.services).isEmpty {
            user.services = InterestTags.serialize(persona.services)
        }
        user.isPublic = true
        // Demo users opt in to activity faces so the Browse feed demos the
        // feature; a human's explicit choice (non-nil) is never overridden.
        if user.showActivityFaces == nil { user.showActivityFaces = true }
        try await user.save(on: db)
        let userID = try user.requireID()

        // Stock portrait (pravatar.cc, free stock photos) — only when missing.
        if user.avatarData == nil {
            if let data = await fetchAvatar(index: persona.avatarIndex, app: app) {
                user.avatarData = data
                user.avatarContentType = "image/jpeg"
                try await user.save(on: db)
            }
        }

        // Saved titles, with real posters via OMDb when configured.
        let existingSaved = Set(
            try await SavedMovie.query(on: db)
                .filter(\.$user.$id == userID)
                .all()
                .map(\.imdbID)
        )
        var details: [String: OMDBMovieDetail] = [:]
        for title in persona.saved where !existingSaved.contains(title.imdbID) {
            if let omdb, details[title.imdbID] == nil {
                details[title.imdbID] = try? await omdb.detail(imdbID: title.imdbID)
            }
            let detail = details[title.imdbID]
            let poster: String? = {
                guard let p = detail?.poster, p != "N/A", !p.isEmpty else { return nil }
                return p
            }()
            try await SavedMovie(
                userID: userID,
                imdbID: title.imdbID,
                title: detail?.title ?? title.title,
                year: detail?.year ?? title.year,
                posterURL: poster
            ).save(on: db)
        }

        // A few thumbs-up ratings so Taste Match has something to chew on.
        let existingRatings = Set(
            try await ReelRating.query(on: db)
                .filter(\.$user.$id == userID)
                .all()
                .map(\.imdbID)
        )
        for imdbID in persona.loved where !existingRatings.contains(imdbID) {
            if let omdb, details[imdbID] == nil {
                details[imdbID] = try? await omdb.detail(imdbID: imdbID)
            }
            let genres = details[imdbID]?.genre?
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            try await ReelRating(userID: userID, imdbID: imdbID, rating: .up, genres: genres)
                .save(on: db)
        }
    }

    // MARK: - Enrich pre-existing accounts

    /// The display name of the account whose friends list should look full.
    /// Its own profile is left untouched (it's the account the owner signs
    /// into), but every other user auto-befriends it.
    private static var friendTargetName: String {
        Environment.get("DEMO_FRIEND_TARGET") ?? "TestingAccount"
    }

    /// Gives every non-roster account a full profile too: real name, bio,
    /// interests, services, a stock portrait, and (only when the account has
    /// no saved titles of its own) a themed saved list + a few loved ratings.
    /// Fill-blanks-only, so anything a human typed stays. The friend-target
    /// account is skipped — the owner signs into that one.
    private static func enrichRemainingUsers(_ app: Application, omdb: OMDBService?) async {
        do {
            let demoEmails = Set(personas.map(\.email))
            let demoHandles = Set(personas.map(\.handle))
            let targetName = friendTargetName.lowercased()
            let candidates = try await User.query(on: app.db).all()
                .filter { !demoEmails.contains($0.email) && !demoHandles.contains($0.displayName) }
                .filter { !$0.email.hasSuffix("@demo.moviebuff.app") }
                .filter { $0.displayName.lowercased() != targetName }
                .sorted { ($0.id?.uuidString ?? "") < ($1.id?.uuidString ?? "") }
            guard !candidates.isEmpty else { return }
            for (index, user) in candidates.enumerated() {
                do {
                    try await enrich(user, with: fillers[index % fillers.count], omdb: omdb, app: app)
                } catch {
                    app.logger.warning("Demo enrich failed for \(user.displayName): \(error)")
                }
            }
            app.logger.info("Enriched \(candidates.count) existing account(s) with full profiles.")
        } catch {
            app.logger.warning("Demo enrichment pass failed: \(error)")
        }
    }

    private static func enrich(_ user: User, with filler: FillerProfile, omdb: OMDBService?, app: Application) async throws {
        let db = app.db

        if user.name?.isEmpty != false { user.name = filler.fullName }
        if user.bio?.isEmpty != false { user.bio = filler.bio }
        if InterestTags.parse(user.interests).isEmpty {
            user.interests = InterestTags.serialize(filler.interests)
        }
        if InterestTags.parse(user.services).isEmpty {
            user.services = InterestTags.serialize(filler.services)
        }
        user.isPublic = true
        if user.showActivityFaces == nil { user.showActivityFaces = true }
        try await user.save(on: db)
        let userID = try user.requireID()

        if user.avatarData == nil, let data = await fetchAvatar(index: filler.avatarIndex, app: app) {
            user.avatarData = data
            user.avatarContentType = "image/jpeg"
            try await user.save(on: db)
        }

        // Only hand out a taste if the account has none of its own — unlike the
        // roster, these are real test accounts and shouldn't get titles mixed
        // into lists someone curated by hand.
        let savedCount = try await SavedMovie.query(on: db).filter(\.$user.$id == userID).count()
        guard savedCount == 0 else { return }

        var details: [String: OMDBMovieDetail] = [:]
        for title in filler.saved {
            if let omdb, details[title.imdbID] == nil {
                details[title.imdbID] = try? await omdb.detail(imdbID: title.imdbID)
            }
            let detail = details[title.imdbID]
            let poster: String? = {
                guard let p = detail?.poster, p != "N/A", !p.isEmpty else { return nil }
                return p
            }()
            try await SavedMovie(
                userID: userID,
                imdbID: title.imdbID,
                title: detail?.title ?? title.title,
                year: detail?.year ?? title.year,
                posterURL: poster
            ).save(on: db)
        }

        let ratingCount = try await ReelRating.query(on: db).filter(\.$user.$id == userID).count()
        guard ratingCount == 0 else { return }
        for imdbID in filler.loved {
            if let omdb, details[imdbID] == nil {
                details[imdbID] = try? await omdb.detail(imdbID: imdbID)
            }
            let genres = details[imdbID]?.genre?
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            try await ReelRating(userID: userID, imdbID: imdbID, rating: .up, genres: genres)
                .save(on: db)
        }
    }

    // MARK: - Auto-befriend the test account

    /// Makes every other account an accepted friend of the target account
    /// (default "TestingAccount", override with `DEMO_FRIEND_TARGET`), so its
    /// friends list is fully populated. Existing rows are respected: pending
    /// invites get accepted, blocked stays blocked.
    private static func befriendTarget(_ app: Application) async {
        do {
            let allUsers = try await User.query(on: app.db).all()
            guard let target = allUsers.first(where: {
                $0.displayName.lowercased() == friendTargetName.lowercased()
            }), let targetID = target.id else {
                app.logger.notice("Demo friend target '\(friendTargetName)' not found — skipping auto-befriend.")
                return
            }

            let existing = try await Friendship.query(on: app.db)
                .group(.or) { or in
                    or.filter(\.$requester.$id == targetID)
                    or.filter(\.$addressee.$id == targetID)
                }
                .all()
            var byOtherUser: [UUID: Friendship] = [:]
            for friendship in existing {
                let other = friendship.$requester.id == targetID
                    ? friendship.$addressee.id
                    : friendship.$requester.id
                byOtherUser[other] = friendship
            }

            var added = 0
            for user in allUsers {
                guard let userID = user.id, userID != targetID else { continue }
                if let friendship = byOtherUser[userID] {
                    guard friendship.status == .pending else { continue }  // accepted/blocked: leave as-is
                    friendship.status = .accepted
                    try await friendship.save(on: app.db)
                    added += 1
                } else {
                    try await Friendship(requesterID: userID, addresseeID: targetID, status: .accepted)
                        .save(on: app.db)
                    added += 1
                }
            }
            if added > 0 {
                app.logger.info("Auto-befriended \(added) user(s) with \(target.displayName).")
            }
        } catch {
            app.logger.warning("Demo auto-befriend failed: \(error)")
        }
    }

    private static func fetchAvatar(index: Int, app: Application) async -> Data? {
        let url = "https://i.pravatar.cc/300?img=\(index)"
        do {
            let response = try await app.client.get(URI(string: url))
            guard response.status == .ok, var body = response.body,
                  let data = body.readData(length: body.readableBytes),
                  !data.isEmpty else { return nil }
            return data
        } catch {
            app.logger.notice("Demo avatar fetch failed (\(url)): \(error)")
            return nil
        }
    }

    // MARK: - Friend auto-accept

    /// Demo users accept friend requests within a minute, so adding one from the
    /// app actually produces a working friends list.
    private static func acceptPendingRequests(_ app: Application) async {
        do {
            // Match by roster email OR handle, so hand-made demo accounts that
            // were upgraded in place (different email) also auto-accept.
            let demoIDs = try await User.query(on: app.db)
                .group(.or) { or in
                    or.filter(\.$email ~~ personas.map(\.email))
                    or.filter(\.$displayName ~~ personas.map(\.handle))
                }
                .all()
                .compactMap(\.id)
            guard !demoIDs.isEmpty else { return }
            let pending = try await Friendship.query(on: app.db)
                .filter(\.$addressee.$id ~~ demoIDs)
                .filter(\.$status == .pending)
                .all()
            for friendship in pending {
                friendship.status = .accepted
                try await friendship.save(on: app.db)
                app.logger.info("Demo user auto-accepted friend request \(friendship.id?.uuidString ?? "?")")
            }

            // Also accept shared-list invites where the demo user is the one
            // being asked (the pair member who didn't send the request).
            let demoIDSet = Set(demoIDs)
            let pendingLists = try await SharedList.query(on: app.db)
                .filter(\.$status == SharedList.Status.pending.rawValue)
                .group(.or) { or in
                    or.filter(\.$userA.$id ~~ demoIDs)
                    or.filter(\.$userB.$id ~~ demoIDs)
                }
                .all()
            for list in pendingLists {
                let invited = list.$requestedBy.id == list.$userA.id ? list.$userB.id : list.$userA.id
                guard demoIDSet.contains(invited) else { continue }
                list.status = SharedList.Status.accepted.rawValue
                try await list.save(on: app.db)
                // Persistent heads-up for the requester (no Request context here,
                // so push is skipped — the inbox notification is what matters).
                if let demoUser = try? await User.find(invited, on: app.db) {
                    let label: String = {
                        if let name = demoUser.name, !name.isEmpty { return "\(name) (\(demoUser.displayName))" }
                        return demoUser.displayName
                    }()
                    try? await UserNotification(
                        userID: list.$requestedBy.id,
                        type: "shared_list_accepted",
                        title: "\(label) accepted your shared list",
                        body: "Your shared watchlist is live — start adding movies from their profile.",
                        communityID: nil
                    ).save(on: app.db)
                }
                app.logger.info("Demo user auto-accepted shared list \(list.id?.uuidString ?? "?")")
            }
        } catch {
            app.logger.warning("Demo friend auto-accept failed: \(error)")
        }
    }
}
