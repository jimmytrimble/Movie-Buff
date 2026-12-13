import Fluent

/// Seeds the official, always-live communities so the feature is never empty. Idempotent:
/// re-running only inserts slugs that don't already exist, so it's safe at every boot.
struct SeedOfficialCommunities: AsyncMigration {
    static let guidelines = """
    Welcome! A few ground rules to keep this a good place:
    • Be kind and respectful — no harassment, hate speech, or personal attacks.
    • Keep it about movies & TV. No spam or self-promotion.
    • Use spoiler warnings.
    • No explicit, illegal, or NSFW content.
    Reports are reviewed, and violations may result in content removal or a ban.
    """

    private struct Seed {
        let name, slug, category, color, description: String
        /// Optional cover image URL — use your own art, CC0/licensed images, or TMDb
        /// artwork (attributed). Leave nil to use the generated color+icon cover.
        var imageURL: String? = nil
    }

    private static let seeds: [Seed] = [
        // Franchises / titles people gather around
        .init(name: "Marvel", slug: "marvel", category: "Superhero", color: "E23636",
              description: "The MCU and beyond — assemble with fellow fans."),
        .init(name: "Star Wars", slug: "star-wars", category: "Sci-Fi", color: "1E3A8A",
              description: "A galaxy far, far away — films, series, and lore."),
        .init(name: "Hunger Games", slug: "hunger-games", category: "Sci-Fi", color: "D97706",
              description: "Panem, the arena, and the Mockingjay."),
        .init(name: "Silo", slug: "silo", category: "Sci-Fi", color: "64748B",
              description: "Life inside the Silo and the mystery outside."),
        // Genres
        .init(name: "Rom-Coms", slug: "rom-coms", category: "Romance", color: "F472B6",
              description: "Meet-cutes, grand gestures, and happy endings."),
        .init(name: "Horror", slug: "horror", category: "Horror", color: "7F1D1D",
              description: "Scares, slashers, and things that go bump in the night."),
        .init(name: "Comedy", slug: "comedy", category: "Comedy", color: "F59E0B",
              description: "Laugh-out-loud picks and comfort rewatches."),
        .init(name: "Sci-Fi", slug: "sci-fi", category: "Sci-Fi", color: "2563EB",
              description: "Space, time, and everything in between."),
        .init(name: "Thriller", slug: "thriller", category: "Thriller", color: "0F766E",
              description: "Edge-of-your-seat suspense and twists."),
        .init(name: "Anime", slug: "anime", category: "Anime", color: "EC4899",
              description: "From shonen epics to Studio Ghibli classics."),
        .init(name: "A24 & Indie", slug: "a24-indie", category: "Indie", color: "111827",
              description: "Arthouse, indie darlings, and festival gems."),
        .init(name: "Classics", slug: "classics", category: "Classics", color: "B45309",
              description: "Timeless films worth revisiting."),
    ]

    func prepare(on database: any Database) async throws {
        for seed in Self.seeds {
            if let existing = try await Community.query(on: database)
                .filter(\.$slug == seed.slug)
                .first() {
                // Backfill a newly-provided image URL onto an already-seeded community.
                if existing.coverImageURL == nil, let url = seed.imageURL {
                    existing.coverImageURL = url
                    try await existing.save(on: database)
                }
                continue
            }
            let community = Community(
                name: seed.name,
                slug: seed.slug,
                description: seed.description,
                category: seed.category,
                coverColorHex: seed.color,
                coverImageURL: seed.imageURL,
                isOfficial: true,
                status: .live,
                guidelines: Self.guidelines
            )
            try await community.save(on: database)
        }
    }

    func revert(on database: any Database) async throws {
        try await Community.query(on: database).filter(\.$isOfficial == true).delete()
    }
}
