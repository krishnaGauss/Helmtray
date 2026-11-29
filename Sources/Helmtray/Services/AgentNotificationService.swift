import AppKit
import UserNotifications

/// A button pressed on a notification banner or floating card.
enum NotificationAction: String, Sendable {
    case allow
    case deny
    case inspect
    case respond
}

/// Surfaces approval requests outside the popover.
@MainActor
protocol AgentNotifying: AnyObject {
    /// Set by the Inbox: called when a banner / floating card button is pressed.
    var onAction: (@MainActor (UUID, NotificationAction) -> Void)? { get set }
    /// Whether floating quick-approve cards are preferred over banners (ignored when unbundled: always cards).
    var prefersFloatingCards: Bool { get set }
    func prepare()
    func present(_ request: ApprovalRequest)
    func dismiss(_ id: UUID)
    func announce(title: String, body: String)
}

/// Native `UNUserNotificationCenter` banners with Allow / Deny / Inspect when running as `Helmtray.app`,
/// and the floating `NSPanel` cards otherwise (bare `swift run`) or whenever the user prefers them.
///
/// `UNUserNotificationCenter.current()` traps in a process without a bundle identifier, so it is only
/// ever touched behind `isBundled`.
@MainActor
final class AgentNotificationService: NSObject, AgentNotifying {
    static let approvalCategory = "HELMTRAY_APPROVAL"
    static let elicitationCategory = "HELMTRAY_ELICITATION"
    static let infoCategory = "HELMTRAY_INFO"
    nonisolated static let requestIDKey = "requestID"

    /// `true` only inside a real `.app` bundle with an identifier.
    static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    var onAction: (@MainActor (UUID, NotificationAction) -> Void)? {
        didSet { panel.onAction = onAction }
    }
    var prefersFloatingCards = true

    private let panel = FloatingAlertPanelController()
    private var isPrepared = false

    private var usesBanners: Bool { Self.isBundled && !prefersFloatingCards }

    func prepare() {
        guard !isPrepared else { return }
        isPrepared = true
        guard Self.isBundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let allow = UNNotificationAction(identifier: NotificationAction.allow.rawValue, title: "Allow", options: [])
        let deny = UNNotificationAction(identifier: NotificationAction.deny.rawValue, title: "Deny", options: [.destructive])
        let inspect = UNNotificationAction(identifier: NotificationAction.inspect.rawValue, title: "Inspect", options: [.foreground])
        let respond = UNNotificationAction(identifier: NotificationAction.respond.rawValue, title: "Respond", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.approvalCategory, actions: [allow, deny, inspect], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.elicitationCategory, actions: [respond], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.infoCategory, actions: [], intentIdentifiers: []),
        ])
        // Async API on purpose: a completion closure formed here would be inferred @MainActor, and
        // UserNotifications calls it on a background queue — a Swift 6 isolation trap at runtime.
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge]) }
    }

    func present(_ request: ApprovalRequest) {
        prepare()
        if usesBanners {
            postBanner(for: request)
            if request.risk.level == .high { NSSound(named: "Basso")?.play() }
        } else {
            panel.show(request)
        }
    }

    func dismiss(_ id: UUID) {
        panel.remove(id)
        guard Self.isBundled else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
    }

    func announce(title: String, body: String) {
        prepare()
        guard Self.isBundled else {
            panel.showInfo(title: title, body: body)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.infoCategory
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    private func postBanner(for request: ApprovalRequest) {
        let content = UNMutableNotificationContent()
        let isElicitation = request.kind == .elicitation
        content.title = isElicitation ? "\(request.toolName) needs input" : "\(request.risk.level.title) · \(request.toolName)"
        content.subtitle = request.projectLabel
        content.body = [request.risk.reasons.joined(separator: " · "), request.headline]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        content.categoryIdentifier = isElicitation ? Self.elicitationCategory : Self.approvalCategory
        content.userInfo = [Self.requestIDKey: request.id.uuidString]
        content.threadIdentifier = request.projectLabel
        content.sound = .default
        content.interruptionLevel = request.risk.level == .high ? .timeSensitive : .active
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: request.id.uuidString, content: content, trigger: nil)
        )
    }

    fileprivate func handleResponse(requestID: String?, actionIdentifier: String) {
        guard let requestID, let id = UUID(uuidString: requestID) else { return }
        let action: NotificationAction = switch actionIdentifier {
        case NotificationAction.allow.rawValue: .allow
        case NotificationAction.deny.rawValue: .deny
        case NotificationAction.respond.rawValue: .respond
        default: .inspect // tapping the banner body
        }
        onAction?(id, action)
    }
}

extension AgentNotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let requestID = response.notification.request.content.userInfo[Self.requestIDKey] as? String
        let actionIdentifier = response.actionIdentifier
        Task { @MainActor in
            self.handleResponse(requestID: requestID, actionIdentifier: actionIdentifier)
        }
        completionHandler()
    }

    /// Show banners even while Helmtray is the active app (a menu bar app often is).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
