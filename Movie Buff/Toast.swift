import SwiftUI

/// App-wide lightweight toast presenter. Call `Toasts.shared.show(...)` from anywhere;
/// the overlay (attached once at the app root via `.toastOverlay()`) renders it.
@Observable
@MainActor
final class Toasts {
    static let shared = Toasts()
    private init() {}

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let icon: String
    }

    private(set) var current: Toast?
    private var dismissTask: Task<Void, Never>?

    /// Show a friendly message. `icon` defaults to a gentle info symbol.
    func show(_ message: String, icon: String = "exclamationmark.bubble.fill") {
        current = Toast(message: message, icon: icon)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_400_000_000)
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }

    /// Convenience for errors: maps to a user-friendly message first.
    func showError(_ error: Error) {
        show(UserError.friendly(error))
    }

    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }
}

private struct ToastOverlay: ViewModifier {
    @Environment(Toasts.self) private var toasts

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast = toasts.current {
                HStack(spacing: 10) {
                    Image(systemName: toast.icon)
                        .foregroundStyle(Theme.accent)
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { toasts.dismiss() }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: toasts.current)
    }
}

extension View {
    /// Attach once at the app root so `Toasts.shared` messages appear everywhere.
    func toastOverlay() -> some View { modifier(ToastOverlay()) }
}

/// Maps raw errors to friendly, user-facing copy. Server-provided reasons (Vapor `Abort`
/// messages) are already human-readable, so those pass through; the rest become generic.
enum UserError {
    static func friendly(_ error: Error) -> String {
        if let api = error as? APIError {
            switch api {
            case .server(let status, let message):
                if status == 401 { return "Please sign in again to continue." }
                if status >= 500 {
                    return "Our servers are having a moment. Please try again shortly."
                }
                if let message, !message.isEmpty { return message }
                return "Something went wrong. Please try again."
            case .network:
                return offlineOrGeneric(error)
            case .invalidURL, .invalidResponse, .decoding:
                return "Something went wrong. Please try again."
            }
        }
        return offlineOrGeneric(error)
    }

    private static func offlineOrGeneric(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return "You appear to be offline. Check your connection and try again."
        }
        return "Something went wrong. Please try again."
    }
}
