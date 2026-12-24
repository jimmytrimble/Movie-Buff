import Fluent

/// Seeds `game_pool` with ~100 internationally famous, broadly recognizable
/// movies across decades and genres. The list order IS the play order
/// (sort_key = index): it's a fixed hand-shuffle that mixes eras, genres, and
/// difficulty so consecutive days never feel samey — not alphabetical, not
/// chronological.
///
/// Rules for entries:
/// - `title` is the movie's exact common title (what OMDB search will match).
/// - `year` is the release year, used to disambiguate remakes at resolve time.
/// - `emoji` is a 3–7 emoji PLOT summary (iconic elements, never letters or a
///   literal spelling of the title) — shown as part of clue 1.
///
/// imdbIDs are intentionally absent: the daily job resolves title+year via
/// OMDB search when an entry is selected, so a stale/typo'd ID can't ship.
struct SeedGamePool: AsyncMigration {
    // (title, year, emoji) — order is the fixed shuffled schedule.
    private static let entries: [(String, String, String)] = [
        ("Jurassic Park", "1993", "🦖🧬🏝️🚙😱"),
        ("When Harry Met Sally...", "1989", "🗽🥪😏📞💒"),
        ("The Shining", "1980", "🏨❄️🪓👭📝"),
        ("Spirited Away", "2001", "👧🐉🛁👻🍜"),
        ("Die Hard", "1988", "🏢🎄🔫🦶💥"),
        ("Finding Nemo", "2003", "🐠🌊🦈👨‍👦🔍"),
        ("Clueless", "1995", "👛💄🚗🎀📋"),
        ("The Godfather", "1972", "🍊🐴💍🔫👨‍👦"),
        ("Get Out", "2017", "☕🌀🏡📷😱"),
        ("Singin' in the Rain", "1952", "☔🎬🎤💃🎶"),
        ("Titanic", "1997", "🚢🧊💑🎻🌊"),
        ("Up", "2009", "🎈🏠👴🐦🤝"),
        ("Mean Girls", "2004", "🏫👧📕👑🚌"),
        ("The Matrix", "1999", "💊🕶️🤖🥋📞"),
        ("Rocky", "1976", "🥊🥚🏃🪜🔔"),
        ("Toy Story", "1995", "🤠🚀🧸👦📦"),
        ("Jaws", "1975", "🦈🏖️🚤🎣😱"),
        ("Avengers: Endgame", "2019", "🧤💎⏳🦸💥"),
        ("Casablanca", "1942", "🍸✈️🎹💔🌍"),
        ("Shrek", "2001", "👹🐴👸🏰🧅"),
        ("The Silence of the Lambs", "1991", "🦋👮‍♀️🧠🍷🕳️"),
        ("La La Land", "2016", "🎹💃🌆⭐💔"),
        ("E.T. the Extra-Terrestrial", "1982", "👽🚲🌕☎️🍬"),
        ("Gladiator", "2000", "🗡️🏟️👑✊🌾"),
        ("Frozen", "2013", "❄️👭⛄🏰🎶"),
        ("The Dark Knight", "2008", "🦇🤡💰🏙️💥"),
        ("Pulp Fiction", "1994", "💼🕺💉🍔🔫"),
        ("The Wizard of Oz", "1939", "🌪️👠🛤️🦁🧙‍♀️"),
        ("Alien", "1979", "🚀🥚👾😱🐱"),
        ("Forrest Gump", "1994", "🍫🏃🪶🏓🦐"),
        ("Coco", "2017", "🎸💀🌼👦🎶"),
        ("Pretty Woman", "1990", "💄🛍️🎻🌹🤵"),
        ("Star Wars: Episode IV - A New Hope", "1977", "🚀👸🤖⚔️💥"),
        ("Parasite", "2019", "🏠📦🍑⛈️🔪"),
        ("Raiders of the Lost Ark", "1981", "🎩🪢🐍🏺👻"),
        ("The Exorcist", "1973", "👧🛏️✝️🌀😱"),
        ("Terminator 2: Judgment Day", "1991", "🤖👦🏍️🔫👍"),
        ("Ratatouille", "2007", "🐀👨‍🍳🍲📰👃"),
        ("The Shawshank Redemption", "1994", "⛏️🧱📜🌧️🏖️"),
        ("Grease", "1978", "🚗💇‍♀️🎤🎢❤️"),
        ("Inception", "2010", "😴🌀🏙️💭⏳"),
        ("Halloween", "1978", "🔪🏘️🎃👻😱"),
        ("Slumdog Millionaire", "2008", "💰❓📺👦❤️"),
        ("Monsters, Inc.", "2001", "👹🚪👧😱⚡"),
        ("Notting Hill", "1999", "📚🎬💙🚪🌸"),
        ("The Sixth Sense", "1999", "👦👻🧊😨🤫"),
        ("Avatar", "2009", "🔵🌳🏹🚁🌌"),
        ("Home Alone", "1990", "🏠👦🎄🪤😱"),
        ("Goodfellas", "1990", "🍝🔫💵🚁🤵"),
        ("The Little Mermaid", "1989", "🧜‍♀️🦀🔱🗣️💋"),
        ("Mad Max: Fury Road", "2015", "🚗🏜️💀⛽🎸"),
        ("It's a Wonderful Life", "1946", "🌉😇🔔🎄💰"),
        ("Black Panther", "2018", "🐆👑🏔️💜⚔️"),
        ("Bridesmaids", "2011", "👰💍✈️🤮🎀"),
        ("The Lord of the Rings: The Fellowship of the Ring", "2001", "💍🌋🧙‍♂️🗡️🦅"),
        ("Scream", "1996", "📞🔪🎭🏠🍿"),
        ("Spider-Man: Into the Spider-Verse", "2018", "🕷️🎨🌀👦🗽"),
        ("Some Like It Hot", "1959", "🎷👗🚂💋🛥️"),
        ("Harry Potter and the Sorcerer's Stone", "2001", "⚡🦉🏰🧹🪄"),
        ("Crazy Rich Asians", "2018", "💍✈️🏝️👵💸"),
        ("Rear Window", "1954", "📷🪟🦵🔪🕵️"),
        ("The Incredibles", "2004", "🦸👨‍👩‍👧‍👦🏝️🤖👔"),
        ("Braveheart", "1995", "⚔️🎨🐎🏰😤"),
        ("Ghostbusters", "1984", "👻🏢⚡🚗🏙️"),
        ("The Truman Show", "1998", "📺🚪⛵🌅🎬"),
        ("Whiplash", "2014", "🥁🩸😠🎺🏆"),
        ("Beauty and the Beast", "1991", "🌹📚🏰🕯️💛"),
        ("Saving Private Ryan", "1998", "🪖🏖️✉️🔭🌉"),
        ("The Hangover", "2009", "🍺🐯👶🦷🎰"),
        ("Interstellar", "2014", "🚀🌽⏳🕳️📚"),
        ("The Princess Bride", "1987", "📖🗡️👸🐀💞"),
        ("Superbad", "2007", "🍺🛒👮🎉😂"),
        ("Kill Bill: Vol. 1", "2003", "👰⚔️💛🐍✈️"),
        ("10 Things I Hate About You", "1999", "📝🏫🎤💐😍"),
        ("Inside Out", "2015", "🧠😊😢😡🎛️"),
        ("The Grand Budapest Hotel", "2014", "🏨🎨🍰🔑🛷"),
        ("King Kong", "1933", "🦍🏝️🏙️✈️👱‍♀️"),
        ("Dirty Dancing", "1987", "💃🍉🏕️🕺🙌"),
        ("Edward Scissorhands", "1990", "✂️🏰❄️💇‍♀️💔"),
        ("My Neighbor Totoro", "1988", "🌳👧👧🚌🌧️"),
        ("Speed", "1994", "🚌💣🚦👮💨"),
        ("The Breakfast Club", "1985", "🏫🪑📚😢✊"),
        ("Deadpool", "2016", "🗡️🔫😂🩹❤️"),
        ("Moana", "2016", "🌊⛵🐔🪝🌺"),
        ("No Country for Old Men", "2007", "💼💵🔫🪙😶"),
        ("The Notebook", "2004", "📓💑🌧️🚣🏡"),
        ("Vertigo", "1958", "🌀🏙️👱‍♀️⛪😵"),
        ("Guardians of the Galaxy", "2014", "🚀🦝🌳🎧💃"),
        ("A Quiet Place", "2018", "🤫👹🌽👂👶"),
        ("Amélie", "2001", "👩🥄🗼📷💘"),
        ("Top Gun", "1986", "✈️😎🏐🎖️🕶️"),
        ("Shaun of the Dead", "2004", "🧟🍺🏏💿🎯"),
        ("Snow White and the Seven Dwarfs", "1937", "🍎👸⛏️💤💋"),
        ("Fight Club", "1999", "👊🧼💥🛋️🏢"),
        ("Charlie and the Chocolate Factory", "2005", "🍫🎟️🏭👦🛗"),
        ("The Social Network", "2010", "💻🎓⚖️💔📈"),
        ("Crouching Tiger, Hidden Dragon", "2000", "⚔️🎋🕊️🏯💚"),
        ("Groundhog Day", "1993", "⏰🔁❄️📺💘"),
        ("Legally Blonde", "2001", "👱‍♀️💗🐶⚖️🎓"),
        ("Zootopia", "2016", "🐰👮🦊🏙️🕵️"),
        ("The Lion King", "1994", "👶🦁😢🐗🌅"),
        ("Django Unchained", "2012", "🤠⛓️🐎🔫🏚️"),
        ("Love Actually", "2003", "🎄❤️🪧🎷✈️"),
        ("Back to the Future", "1985", "⏰🚗⚡🎸👨‍🔬"),
    ]

    func prepare(on database: any Database) async throws {
        let pool = Self.entries.enumerated().map { index, entry in
            GamePoolEntry(title: entry.0, year: entry.1, emoji: entry.2, sortKey: index)
        }
        try await pool.create(on: database)
    }

    func revert(on database: any Database) async throws {
        try await GamePoolEntry.query(on: database).delete()
    }
}
