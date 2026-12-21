import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Design system

extension Theme {
    enum Metrics {
        static let card: CGFloat = 14
        static let control: CGFloat = 12
    }
}

/// User-selectable appearance. Persisted via `@AppStorage("appThemeMode")` and applied
/// at the app root with `.preferredColorScheme`. `system` follows the device setting.
enum AppThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light:  return "sun.max.fill"
        case .dark:   return "moon.fill"
        }
    }

    /// `nil` for `system` so SwiftUI defers to the device appearance.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }
}

/// Shared storage key + resolver for the selected appearance.
extension AppThemeMode {
    static let storageKey = "appThemeMode"
    static func current(_ raw: String) -> AppThemeMode { AppThemeMode(rawValue: raw) ?? .system }
}

/// Movie/TV interest tags offered at sign-up and in the profile editor. These align with
/// seeded communities so the "Theaters" tab can suggest groups to join.
enum InterestOptions {
    static let all: [String] = [
        "Action", "Comedy", "Horror", "Sci-Fi", "Thriller", "Romance", "Rom-Coms",
        "Anime", "Fantasy", "Documentary", "Marvel", "Star Wars",
        "Hunger Games", "Silo", "Indie", "Classics",
    ]
}

/// A wrapping flow layout (left-to-right, wraps to new rows), for chip clusters.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxRowWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                maxRowWidth = max(maxRowWidth, x - spacing)
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, x - spacing)
        return CGSize(width: min(maxRowWidth, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// A wrapping grid of toggleable chips for multi-select (interests, etc.).
struct SelectableChips: View {
    let options: [String]
    @Binding var selected: Set<String>

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(options, id: \.self) { option in
                let isOn = selected.contains(option)
                Button {
                    if isOn { selected.remove(option) } else { selected.insert(option) }
                } label: {
                    Text(option)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isOn ? Theme.onAccent : Theme.textPrimary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(isOn ? Theme.accent : Theme.fill, in: Capsule())
                        .overlay(Capsule().stroke(isOn ? Color.clear : Theme.divider, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Card container: surface fill, hairline border, and a soft lift shadow. The caller
/// supplies internal padding. Uses continuous (squircle) corners for a softer feel.
struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = Theme.Metrics.card
    var fill: Color = Theme.surface
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(highlighted ? Theme.accent.opacity(0.45) : Theme.hairline,
                            lineWidth: highlighted ? 1.5 : 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
    }
}

extension View {
    /// Standard elevated card surface (fill + hairline + soft shadow).
    func cardStyle(
        cornerRadius: CGFloat = Theme.Metrics.card,
        fill: Color = Theme.surface,
        highlighted: Bool = false
    ) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius, fill: fill, highlighted: highlighted))
    }

    /// Gold capsule styling for a primary call-to-action label.
    func goldCapsule(horizontal: CGFloat = 16, vertical: CGFloat = 9) -> some View {
        self
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .background(Theme.accentGradient, in: Capsule())
    }
}

extension View {
    /// A flat, full-width list row (no card) for the social/no-cards list style:
    /// vertical padding plus a leading-inset hairline underneath. Pair with a
    /// `VStack(spacing: 0)` so the dividers form a continuous list.
    func flatListRow(inset: CGFloat = 52, showsDivider: Bool = true) -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle()
                        .fill(Theme.divider)
                        .frame(height: 0.5)
                        .padding(.leading, inset)
                }
            }
    }
}

/// Standard section header: bold title + optional count pill + optional trailing control.
struct SectionHeader<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, count: Int? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.count = count
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            if let count {
                Text("\(count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Theme.fill, in: Capsule())
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// A circular avatar showing a member's initials on the gold gradient. Shared across
/// Friends, Watch Party, and profile surfaces so initials look identical everywhere.
struct InitialAvatar: View {
    let label: String
    var size: CGFloat = 40
    /// Single first initial (true) vs. up to two initials from the first two words.
    var singleInitial: Bool = false
    /// A surface-colored ring, used when avatars overlap in a cluster.
    var ring: Bool = false

    private var initials: String {
        let words = label.split(separator: " ")
        guard let first = words.first, let a = first.first else { return "?" }
        if !singleInitial, words.count > 1, let b = words[1].first {
            return String([a, b]).uppercased()
        }
        return String(a).uppercased()
    }

    var body: some View {
        Circle()
            .fill(Theme.accentGradient)
            .frame(width: size, height: size)
            .overlay(
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .black))
                    .foregroundStyle(Theme.onAccent)
            )
            .overlay(ring ? Circle().stroke(Theme.surface, lineWidth: 2) : nil)
    }
}

// MARK: - Poster placeholder

/// Branded stand-in for poster art that's missing or failed to load: a quiet
/// duotone wash (stable per title), a hairline frame, a film glyph, and the
/// title set like minimalist key art — so the cell looks designed, not broken.
/// Ratio-agnostic; callers apply their own aspect ratio and clip shape.
struct PosterPlaceholder: View {
    let title: String

    /// Deep washes that sit naturally among real posters (which are dark
    /// artwork regardless of the app theme). Picked deterministically from the
    /// title so a given movie always renders the same "poster".
    private static let washes: [(top: Color, bottom: Color)] = [
        (Color(red: 0.17, green: 0.13, blue: 0.05), Color(red: 0.07, green: 0.06, blue: 0.03)),  // gold dusk
        (Color(red: 0.10, green: 0.12, blue: 0.18), Color(red: 0.04, green: 0.05, blue: 0.08)),  // midnight
        (Color(red: 0.15, green: 0.09, blue: 0.13), Color(red: 0.06, green: 0.04, blue: 0.06)),  // plum
        (Color(red: 0.07, green: 0.13, blue: 0.11), Color(red: 0.03, green: 0.06, blue: 0.05)),  // deep teal
    ]

    private var wash: (top: Color, bottom: Color) {
        // djb2 over UTF-8 — stable across launches (unlike `hashValue`).
        var hash = 5381
        for byte in title.utf8 { hash = ((hash << 5) &+ hash) &+ Int(byte) }
        return Self.washes[abs(hash) % Self.washes.count]
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                LinearGradient(colors: [wash.top, wash.bottom],
                               startPoint: .topLeading, endPoint: .bottomTrailing)

                VStack(spacing: width * 0.08) {
                    Image(systemName: "film")
                        .font(.system(size: max(13, width * 0.2), weight: .light))
                        .foregroundStyle(Theme.gold.opacity(0.6))
                    // Tiny thumbnails only get the glyph — a title wouldn't fit.
                    if width >= 70 {
                        Text(title)
                            .font(.system(size: max(11, width * 0.095), weight: .bold, design: .serif))
                            .foregroundStyle(.white.opacity(0.88))
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, width * 0.1)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)

                // Hairline inner frame, like printed key art.
                RoundedRectangle(cornerRadius: max(4, width * 0.04), style: .continuous)
                    .strokeBorder(Theme.gold.opacity(0.25), lineWidth: 1)
                    .padding(max(4, width * 0.035))
            }
        }
    }
}

// MARK: - Haptics

/// Thin wrapper so feedback is one call site and compiles cleanly on non-iOS.
enum Haptics {
    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
    static func warning() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }
    static func light() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
    static func selection() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

// MARK: - Motion

/// Gentle scale + fade as a view scrolls into the viewport. Disabled under
/// Reduce Motion. Apply to poster cards in grids/carousels: `.posterAppear()`.
struct PosterAppear: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // Copy the environment value so the Sendable transition closure doesn't
        // touch main-actor state.
        let reduce = reduceMotion
        return content.scrollTransition { view, phase in
            let active = !reduce && !phase.isIdentity
            return view
                .opacity(active ? 0.4 : 1)
                .scaleEffect(active ? 0.9 : 1)
        }
    }
}

extension View {
    func posterAppear() -> some View { modifier(PosterAppear()) }
}

/// Primary-button press feedback: a subtle dip while pressed (skipped under Reduce Motion).
struct PressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Poster zoom transitions

extension EnvironmentValues {
    /// Namespace for poster → detail zoom transitions, set once per NavigationStack
    /// root. Sources and destinations read it from the environment so grids in
    /// child views don't need namespace plumbing.
    @Entry var posterZoomNamespace: Namespace.ID? = nil
}

private struct PosterZoomSource: ViewModifier {
    let id: String
    @Environment(\.posterZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct PosterZoomDestination: ViewModifier {
    let id: String
    @Environment(\.posterZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

extension View {
    /// Mark a poster link as the origin of a zoom transition (no-op when the
    /// stack hasn't installed a namespace).
    func posterZoomSource(id: String) -> some View { modifier(PosterZoomSource(id: id)) }
    /// Apply to a pushed detail view so it zooms out of its poster.
    func posterZoomDestination(id: String) -> some View { modifier(PosterZoomDestination(id: id)) }
}

// MARK: - Shimmer skeletons

/// A rounded placeholder block with a looping shimmer, for loading states.
struct SkeletonBox: View {
    var cornerRadius: CGFloat = 10
    @State private var phase: CGFloat = -1.1

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Theme.surface)
            .overlay(
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.10), .clear],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .frame(width: geo.size.width)
                        .offset(x: phase * geo.size.width)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .onAppear {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) {
                    phase = 1.1
                }
            }
    }
}

/// A single poster-card placeholder (poster + two text lines).
struct PosterCardSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonBox(cornerRadius: 10)
                .aspectRatio(2/3, contentMode: .fit)
            SkeletonBox(cornerRadius: 4)
                .frame(height: 10)
            SkeletonBox(cornerRadius: 4)
                .frame(width: 40, height: 8)
        }
    }
}

/// A horizontal carousel of poster placeholders with a title bar — mirrors `FeedCarousel`.
struct PosterCarouselSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkeletonBox(cornerRadius: 4)
                .frame(width: 160, height: 18)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        PosterCardSkeleton().frame(width: 120)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// A two-column grid of poster placeholders — mirrors the Saved / category grids.
struct PosterGridSkeleton: View {
    var count: Int = 6
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]
    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(0..<count, id: \.self) { _ in
                PosterCardSkeleton()
            }
        }
        .padding()
    }
}

/// A list-row placeholder (leading swatch + two text bars) — mirrors community
/// rows, friend rows, and other avatar-plus-text lists.
struct ListRowSkeleton: View {
    var rows: Int = 5
    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 12) {
                    SkeletonBox(cornerRadius: 10).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 7) {
                        SkeletonBox(cornerRadius: 4).frame(width: 140, height: 12)
                        SkeletonBox(cornerRadius: 4).frame(width: 90, height: 9)
                    }
                    Spacer()
                }
            }
        }
        .padding(.vertical, 8)
    }
}

/// Chat-history placeholder: a handful of alternating message bubbles.
struct ChatSkeleton: View {
    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<6, id: \.self) { i in
                HStack {
                    if i.isMultiple(of: 3) { Spacer(minLength: 60) }
                    SkeletonBox(cornerRadius: 16)
                        .frame(width: CGFloat(110 + (i * 37) % 90), height: 36)
                    if !i.isMultiple(of: 3) { Spacer(minLength: 60) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
    }
}

// MARK: - Celebration

/// A one-shot confetti burst for peak moments (watch-party match). Renders in a
/// Canvas so it's cheap, ignores touches, and self-clears. No-op under Reduce Motion.
struct ConfettiBurst: View {
    var duration: Double = 1.8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date = .now

    private struct Particle {
        let angle: Double       // launch direction (radians)
        let speed: Double       // points/second
        let spin: Double        // radians/second
        let size: CGFloat
        let color: Color
    }

    private static let palette: [Color] = [
        Theme.gold, Theme.accent, .white, Color(red: 0.95, green: 0.4, blue: 0.4),
        Color(red: 0.45, green: 0.8, blue: 0.5), Color(red: 0.5, green: 0.65, blue: 1.0),
    ]

    private let particles: [Particle] = (0..<42).map { _ in
        Particle(
            angle: Double.random(in: 0..<(2 * .pi)),
            speed: Double.random(in: 140...420),
            spin: Double.random(in: -8...8),
            size: CGFloat.random(in: 5...10),
            color: Self.palette.randomElement() ?? Theme.gold
        )
    }

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    let t = timeline.date.timeIntervalSince(startedAt)
                    guard t >= 0, t < duration else { return }
                    let progress = t / duration
                    let center = CGPoint(x: size.width / 2, y: size.height * 0.4)
                    for particle in particles {
                        let x = center.x + CGFloat(cos(particle.angle) * particle.speed * t)
                        let y = center.y + CGFloat(sin(particle.angle) * particle.speed * t)
                            + CGFloat(260 * t * t)   // gravity
                        var piece = context
                        piece.translateBy(x: x, y: y)
                        piece.rotate(by: .radians(particle.spin * t))
                        piece.opacity = 1 - progress
                        piece.fill(
                            Path(CGRect(x: -particle.size / 2, y: -particle.size / 2,
                                        width: particle.size, height: particle.size * 0.6)),
                            with: .color(particle.color)
                        )
                    }
                }
                .allowsHitTesting(false)
            }
            .onAppear { startedAt = .now }
        }
    }
}

// MARK: - Error (retry) + empty states

/// Standard "something went wrong" view with a Try Again button.
struct RetryErrorView: View {
    var message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 46))
                .foregroundStyle(Theme.textTertiary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button(action: retry) {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

/// Standard empty state: icon + title + message, with an optional call to action.
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 38))
                .foregroundStyle(Theme.gold)
                .frame(width: 92, height: 92)
                .background(Theme.gold.opacity(0.10), in: Circle())
                .overlay(Circle().stroke(Theme.gold.opacity(0.25), lineWidth: 1))
                .scaleEffect(shown ? 1 : 0.6)
                .opacity(shown ? 1 : 0)
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 10)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 14)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Theme.accentGradient, in: Capsule())
                }
                .buttonStyle(.plain)
                .opacity(shown ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .onAppear {
            if reduceMotion {
                shown = true
            } else {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.75)) { shown = true }
            }
        }
    }
}

#Preview("Poster placeholder") {
    ZStack {
        Theme.backgroundGradient.ignoresSafeArea()
        VStack(spacing: 24) {
            HStack(alignment: .top, spacing: 16) {
                // Grid-card size, like the Browse rails.
                PosterPlaceholder(title: "En nombre de otro")
                    .aspectRatio(2/3, contentMode: .fit)
                    .frame(width: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                PosterPlaceholder(title: "The Long Goodbye of a Very Small Film Festival")
                    .aspectRatio(2/3, contentMode: .fit)
                    .frame(width: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: 16) {
                // Thumbnail sizes — glyph only.
                PosterPlaceholder(title: "En nombre de otro")
                    .frame(width: 44, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                PosterPlaceholder(title: "Dune")
                    .frame(width: 92, height: 138)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding()
    }
}
