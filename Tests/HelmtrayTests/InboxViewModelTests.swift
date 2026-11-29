import Foundation
import Testing
@testable import Helmtray

@MainActor
@Suite("Inbox view model")
struct InboxViewModelTests {
    let token = String(repeating: "cd", count: 32)

    private func makeInbox(bridge: FakeBridge = FakeBridge()) async -> (InboxViewModel, FakeBridge, FakeNotifier, FakeSystemActions) {
        let notifier = FakeNotifier()
        let system = FakeSystemActions()
        let rulesURL = FileManager.default.temporaryDirectory.appendingPathComponent("helmtray-rules-\(UUID().uuidString).json")
        let inbox = InboxViewModel(
            bridge: bridge, token: token, installer: FakeInstaller(), notifier: notifier,
            ruleStore: RiskRuleStore(fileURL: rulesURL), system: system,
            defaults: UserDefaults(suiteName: "helmtray-inbox-\(UUID().uuidString)")!,
            factory: ApprovalRequestFactory(readFile: { _ in nil })
        )
        await inbox.start()
        return (inbox, bridge, notifier, system)
    }

    private func request(_ command: String, repo: String = "/code/app", session: String = "s") -> ApprovalRequest {
        let hook = DecodedHook.permission(HookContext(event: .permissionRequest, sessionID: session, cwd: repo),
                                          .bash(command: command, description: nil))
        return ApprovalRequestFactory(readFile: { _ in nil }).make(hook, rules: .empty)!
    }

    @Test("Bridge events enqueue, notify, and resolve through the bridge with the right decision")
    func allowAndDeny() async throws {
        let (inbox, bridge, notifier, _) = await makeInbox()
        #expect(inbox.bridgeState == .listening(port: 47821))
        let safe = request("git status")
        let risky = request("rm -rf build")
        await bridge.emit(.pending(safe))
        await bridge.emit(.pending(risky))
        #expect(inbox.pendingCount == 2)
        #expect(notifier.presented == [safe.id, risky.id])
        #expect(inbox.selected?.id == safe.id)

        inbox.allow(safe.id)
        inbox.denyReasons[risky.id] = "  use make clean  "
        inbox.deny(risky.id)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bridge.resolutions == [safe.id: .allow, risky.id: .deny(reason: "use make clean")])
        #expect(inbox.pending.isEmpty)
        #expect(inbox.history.map(\.status) == [.denied(reason: "use make clean"), .allowed])
        #expect(notifier.dismissed == [safe.id, risky.id])
    }

    @Test("⌘⏎ on High Risk needs a second press; a click allows directly")
    func highRiskKeyboardGuard() async throws {
        let (inbox, bridge, _, _) = await makeInbox()
        let push = request("git push --force")
        await bridge.emit(.pending(push))
        inbox.allowSelectedFromKeyboard()
        #expect(inbox.pendingCount == 1, "first ⌘⏎ only arms")
        #expect(inbox.armedHighRiskID == push.id)
        inbox.allowSelectedFromKeyboard()
        #expect(inbox.pendingCount == 0)

        let again = request("git push -f")
        await bridge.emit(.pending(again))
        inbox.allow(again.id)
        #expect(inbox.pendingCount == 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bridge.resolutions[again.id] == .allow)
    }

    @Test("Grouping by repo · branch and ↑/↓ selection follow display order")
    func groupingAndSelection() async {
        let (inbox, bridge, _, _) = await makeInbox()
        let a1 = request("ls", repo: "/code/a")
        let b1 = request("ls", repo: "/code/b")
        let a2 = request("pwd", repo: "/code/a")
        for item in [a1, b1, a2] { await bridge.emit(.pending(item)) }
        #expect(inbox.groups.map(\.label) == ["a", "b"])
        #expect(inbox.orderedPending.map(\.id) == [a1.id, a2.id, b1.id])

        inbox.moveSelection(by: 1)
        #expect(inbox.selectedID == a2.id)
        inbox.moveSelection(by: 5)
        #expect(inbox.selectedID == b1.id, "clamped at the end")
        inbox.deny(b1.id)
        #expect(inbox.selectedID == a2.id, "selection moves to the neighbour")
        inbox.toggleSelectedExpanded()
        #expect(inbox.isExpanded(a2.id))
    }

    @Test("Expiry moves items to history without answering twice; Terminal defers")
    func expiryAndTerminal() async throws {
        let (inbox, bridge, _, _) = await makeInbox()
        let first = request("npm install")
        let second = request("brew install jq")
        await bridge.emit(.pending(first))
        await bridge.emit(.pending(second))
        await bridge.emit(.expired(first.id))
        inbox.deferToTerminal(second.id)
        try await Task.sleep(for: .milliseconds(50))
        #expect(inbox.history.map(\.status) == [.deferred, .expired])
        #expect(await bridge.resolutions == [second.id: .deferToTerminal], "expired items were already answered by the bridge")
    }

    @Test("History keeps the last 20, shows 10")
    func historyLimit() async {
        let (inbox, bridge, _, _) = await makeInbox()
        for index in 0..<25 {
            let item = request("echo \(index)")
            await bridge.emit(.pending(item))
            inbox.allow(item.id)
        }
        #expect(inbox.history.count == 20)
        #expect(inbox.recentHistory.count == 10)
        #expect(inbox.recentHistory.first?.headline == "echo 24")
    }

    @Test("Elicitations: validated accept, distinct decline/cancel, URL opened only on click")
    func elicitations() async throws {
        let (inbox, bridge, _, system) = await makeInbox()
        await inbox.simulate(.elicitationForm, projectRoot: "/code/app")
        let form = try #require(inbox.pending.first)
        #expect(form.isSimulated && form.kind == .elicitation && form.risk.level == .medium)
        let errors = inbox.submitElicitation(form.id, input: ["replicas": "99"])
        #expect(errors["environment"] == "Required")
        #expect(inbox.pendingCount == 1, "invalid input is never sent")
        #expect(inbox.submitElicitation(form.id, input: ["environment": "staging", "replicas": "3"]).isEmpty)
        #expect(inbox.history.first?.status == .accepted)

        await inbox.simulate(.elicitationURL, projectRoot: nil)
        let link = try #require(inbox.pending.first)
        #expect(system.openedURLs.isEmpty, "never pre-fetched or auto-opened")
        inbox.openElicitationURL(link.id)
        #expect(system.openedURLs.first?.host() == "linear.app")

        await inbox.simulate(.elicitationURL, projectRoot: nil)
        inbox.cancelElicitation(try #require(inbox.pending.first).id)
        await inbox.simulate(.elicitationURL, projectRoot: nil)
        inbox.declineElicitation(try #require(inbox.pending.first).id)
        #expect(inbox.history.prefix(3).map(\.status) == [.declined, .cancelled, .accepted])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bridge.resolutions.isEmpty, "simulated items never reach the bridge")
    }

    @Test("Every simulation scenario produces its tier")
    func simulationTiers() async {
        let (inbox, _, notifier, _) = await makeInbox()
        for scenario in SimulationScenario.allCases {
            await inbox.simulate(scenario, projectRoot: "/code/app")
        }
        let levels = Dictionary(uniqueKeysWithValues: zip(SimulationScenario.allCases, inbox.pending.map(\.risk.level)))
        #expect(levels[.editDiff] == .low)
        #expect(levels[.safeBash] == .low)
        #expect(levels[.envRead] == .high)
        #expect(levels[.forcePush] == .high)
        #expect(levels[.skillShell] == .high)
        #expect(levels[.elicitationForm] == .medium)
        #expect(levels[.elicitationURL] == .medium)
        #expect(notifier.presented.count == SimulationScenario.allCases.count)
    }

    @Test("Notification actions resolve or inspect; install uses the live port + token")
    func notificationActionsAndInstall() async throws {
        let (inbox, bridge, notifier, _) = await makeInbox()
        var inspected = 0
        inbox.onInspect = { inspected += 1 }
        let item = request("make")
        await bridge.emit(.pending(item))
        notifier.onAction?(item.id, .inspect)
        #expect(inspected == 1 && inbox.isExpanded(item.id))
        notifier.onAction?(item.id, .allow)
        #expect(inbox.pending.isEmpty)

        #expect(inbox.hookStatus == .notInstalled)
        await inbox.installHooks()
        #expect(inbox.hookStatus == .installed)
        await inbox.uninstallHooks()
        #expect(inbox.hookStatus == .notInstalled)

        await bridge.emit(.informational(HookContext(event: .stop, sessionID: "s", cwd: "/code/app"), title: nil, message: nil))
        #expect(notifier.announcements == ["Claude finished"])
        await inbox.flushForTermination()
        #expect(await bridge.flushed)
    }

    @Test("Inbox count drives the tab badge; a new request preselects the Inbox while hidden")
    func appStateIntegration() async {
        let (inbox, bridge, _, _) = await makeInbox()
        let state = AppState(inbox: inbox, mcps: .testing(service: FakeMCPService(enabled: [:])),
                             defaults: UserDefaults(suiteName: "helmtray-inbox-app-\(UUID().uuidString)")!)
        #expect(state.selectedTab == .servers)
        await bridge.emit(.pending(request("ls")))
        #expect(state.count(for: .inbox) == 1)
        #expect(state.selectedTab == .inbox)
    }
}
