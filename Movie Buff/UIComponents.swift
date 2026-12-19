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
