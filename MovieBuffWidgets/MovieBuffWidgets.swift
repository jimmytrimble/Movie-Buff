//
//  MovieBuffWidgets.swift
//  MovieBuffWidgets
//
//  "Next Premiere" — home-screen and lock-screen widget showing the next
//  community premiere night the user RSVP'd to. The app mirrors premiere data
//  into the shared app group (see PremiereWidgetBridge in the app target);
//  the widget renders it with zero networking.
//

import WidgetKit
import SwiftUI

// MARK: - Shared contract (keep identical to PremiereWidgetBridge's copy)

nonisolated struct WidgetPremiere: Codable {
    let movieTitle: String
    let communityName: String
    let startsAt: Date
    let imdbID: String?
}

nonisolated enum PremiereStore {
    static let suiteName = "group.JJ.Movie-Buff"
    static let defaultsKey = "widget_premieres"
    /// An event counts as live from its start until this many hours later.
    static let liveWindow: TimeInterval = 4 * 60 * 60

    static func load() -> [WidgetPremiere] {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let data = defaults.data(forKey: defaultsKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let premieres = (try? decoder.decode([WidgetPremiere].self, from: data)) ?? []
        let cutoff = Date().addingTimeInterval(-liveWindow)
        return premieres
            .filter { $0.startsAt > cutoff }
            .sorted { $0.startsAt < $1.startsAt }
    }
}

// MARK: - Timeline

struct PremiereEntry: TimelineEntry {
    let date: Date
    let premiere: WidgetPremiere?

    var isLive: Bool {
        guard let premiere else { return false }
        return premiere.startsAt <= date
    }
}

struct PremiereProvider: TimelineProvider {
    func placeholder(in context: Context) -> PremiereEntry {
        PremiereEntry(
            date: .now,
            premiere: WidgetPremiere(
                movieTitle: "The Godfather",
                communityName: "Crime Classics",
                startsAt: .now.addingTimeInterval(3 * 60 * 60),
                imdbID: nil
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (PremiereEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            completion(PremiereEntry(date: .now, premiere: PremiereStore.load().first))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PremiereEntry>) -> Void) {
        let premieres = PremiereStore.load()
        let now = Date()
        var entries: [PremiereEntry] = []

        // One entry now, plus one at each premiere boundary (start and end of its
        // live window) so the widget flips between countdown → live → next event.
        var boundaries: [Date] = [now]
        for premiere in premieres.prefix(4) {
            if premiere.startsAt > now { boundaries.append(premiere.startsAt) }
            boundaries.append(premiere.startsAt.addingTimeInterval(PremiereStore.liveWindow))
        }
        for boundary in boundaries.sorted() {
            let cutoff = boundary.addingTimeInterval(-PremiereStore.liveWindow)
            let current = premieres.first { $0.startsAt > cutoff }
            entries.append(PremiereEntry(date: boundary, premiere: current))
        }

        // Refresh at least daily so stale data ages out even without app launches.
        let refresh = entries.dropFirst().first?.date ?? now.addingTimeInterval(24 * 60 * 60)
        completion(Timeline(entries: entries, policy: .after(refresh)))
    }
}

// MARK: - Views

struct PremiereWidgetView: View {
    var entry: PremiereEntry
    @Environment(\.widgetFamily) private var family

    private let gold = Color(red: 0.95, green: 0.78, blue: 0.34)

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryInline:
            inline
        case .accessoryRectangular:
            rectangular
        #endif
        default:
            home
        }
    }

    // Lock screen: single line.
    private var inline: some View {
        Group {
            if let premiere = entry.premiere {
                if entry.isLive {
                    Text("🍿 \(premiere.movieTitle) — live now")
                } else {
                    Text("🍿 \(premiere.movieTitle) \(premiere.startsAt, style: .relative)")
                }
            } else {
                Text("🍿 No premieres yet")
            }
        }
    }

    // Lock screen: three lines.
    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let premiere = entry.premiere {
                Text(entry.isLive ? "LIVE NOW" : "NEXT PREMIERE")
                    .font(.caption2.weight(.bold))
                Text(premiere.movieTitle)
                    .font(.headline)
                    .lineLimit(1)
                if entry.isLive {
                    Text(premiere.communityName).font(.caption2).lineLimit(1)
                } else {
                    Text(premiere.startsAt, style: .relative)
                        .font(.caption2)
                }
            } else {
                Text("Movie Buff").font(.headline)
                Text("RSVP to a premiere night to see it here.")
                    .font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Home screen: small & medium.
    private var home: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let premiere = entry.premiere {
                HStack(spacing: 4) {
                    Circle()
                        .fill(entry.isLive ? Color.red : gold)
                        .frame(width: 7, height: 7)
                    Text(entry.isLive ? "LIVE NOW" : "NEXT PREMIERE")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(entry.isLive ? .red : gold)
                }
                Text(premiere.movieTitle)
                    .font(family == .systemSmall ? .headline : .title3.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(premiere.communityName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if entry.isLive {
                    Text("Everyone's pressing play — jump in!")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text("\(premiere.startsAt, style: .relative)  ·  \(premiere.startsAt, style: .time)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            } else {
                Text("🍿").font(.title)
                Text("Premiere Nights")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Text("RSVP to a community premiere and it'll show up here.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Widget

struct MovieBuffWidgets: Widget {
    let kind: String = "MovieBuffPremiereWidget"

    private var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .accessoryInline, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium]
        #endif
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PremiereProvider()) { entry in
            PremiereWidgetView(entry: entry)
                // The container is always the dark cinema gradient, so resolve
                // .primary/.secondary against dark in both system appearances.
                .environment(\.colorScheme, .dark)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [Color(red: 0.09, green: 0.07, blue: 0.13),
                                 Color(red: 0.16, green: 0.11, blue: 0.20)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
        }
        .configurationDisplayName("Next Premiere")
        .description("Counts down to the next premiere night you RSVP'd to.")
        .supportedFamilies(families)
    }
}

#Preview(as: .systemSmall) {
    MovieBuffWidgets()
} timeline: {
    PremiereEntry(
        date: .now,
        premiere: WidgetPremiere(
            movieTitle: "Dune: Part Three",
            communityName: "Sci-Fi Society",
            startsAt: .now.addingTimeInterval(2 * 60 * 60),
            imdbID: nil
        )
    )
    PremiereEntry(
        date: .now,
        premiere: WidgetPremiere(
            movieTitle: "Dune: Part Three",
            communityName: "Sci-Fi Society",
            startsAt: .now.addingTimeInterval(-10 * 60),
            imdbID: nil
        )
    )
}
