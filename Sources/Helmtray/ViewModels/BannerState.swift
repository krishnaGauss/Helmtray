import Foundation
import Observation

/// Transient feedback shown at the top of a tab after an action.
struct FeedbackBanner: Identifiable, Equatable {
    enum Kind: Equatable { case success, info, error }

    let id = UUID()
    let kind: Kind
    let message: String
}

/// Shows one banner at a time and auto-dismisses it (errors linger twice as long).
@MainActor
@Observable
final class BannerState {
    private(set) var current: FeedbackBanner?

    @ObservationIgnored private let duration: Duration
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    init(duration: Duration = .seconds(4)) {
        self.duration = duration
    }

    func show(_ kind: FeedbackBanner.Kind, _ message: String) {
        let banner = FeedbackBanner(kind: kind, message: message)
        current = banner
        dismissTask?.cancel()
        let delay = kind == .error ? duration * 2 : duration
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, self?.current?.id == banner.id else { return }
            self?.current = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }
}
