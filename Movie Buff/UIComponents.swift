import SwiftUI
#if os(iOS)
import UIKit
#endif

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
        content.scrollTransition { view, phase in
            let active = !reduceMotion && !phase.isIdentity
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
                .foregroundStyle(.white.opacity(0.4))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button(action: retry) {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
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

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 54))
                .foregroundStyle(.white.opacity(0.3))
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(.white)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}
