import Foundation
import Observation

/// State and actions for the Servers tab and footer.
@MainActor
@Observable
final class ServersViewModel {
    struct Sections: Equatable {
        var projects: [ProjectContext]
        var other: [DevServer]

        var isEmpty: Bool { projects.isEmpty && other.isEmpty }
    }

    private(set) var servers: [DevServer] = []
    private(set) var hasLoaded = false
    private(set) var stoppingPIDs: Set<Int32> = []
    var errorMessage: String?

    @ObservationIgnored private var isScanning = false
    @ObservationIgnored private let scanner: any PortScanning
    @ObservationIgnored private let control: any ProcessControlling
    @ObservationIgnored private let system: any SystemActionsProviding

    init(
        scanner: any PortScanning = PortScannerService(),
        control: any ProcessControlling = ProcessControlService(),
        system: any SystemActionsProviding = SystemActions()
    ) {
        self.scanner = scanner
        self.control = control
        self.system = system
    }

    // MARK: Derived data

    /// Servers that live inside a Git project — the ones "Stop All" targets.
    /// - Parameter root: limit to one project; `nil` means every project.
    func projectServers(in root: String? = nil) -> [DevServer] {
        servers.filter { $0.isInProject && (root == nil || $0.projectRoot == root) }
    }

    var projectServers: [DevServer] { projectServers() }

    func rssKilobytes(of servers: [DevServer]) -> Int {
        servers.reduce(0) { $0 + $1.rssKilobytes }
    }

    var projectRSSKilobytes: Int { rssKilobytes(of: projectServers) }

    /// Servers matching `query`; with a `projectRoot`, only that project's (no "Other Ports").
    func filtered(query: String, projectRoot: String? = nil) -> [DevServer] {
        servers.filter { (projectRoot == nil || $0.projectRoot == projectRoot) && $0.matches(query) }
    }

    func sections(query: String, projectRoot: String? = nil) -> Sections {
        let grouped = ProjectContext.group(filtered(query: query, projectRoot: projectRoot))
        return Sections(projects: grouped.projects, other: grouped.other)
    }

    func isStopping(_ server: DevServer) -> Bool {
        stoppingPIDs.contains(server.pid)
    }

    // MARK: Scanning

    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let latest = try await scanner.scan()
            if latest != servers { servers = latest }
        } catch {
            errorMessage = "Port scan failed: \(error.localizedDescription)"
        }
        hasLoaded = true
    }

    // MARK: Actions

    func open(_ server: DevServer) {
        guard let url = server.localURL else { return }
        system.open(url)
    }

    func copyAddress(_ server: DevServer) {
        system.copyToPasteboard(Self.address(for: server))
    }

    static func address(for server: DevServer) -> String {
        FrameworkDetector.isHTTP(label: server.framework)
            ? "http://localhost:\(server.primaryPort)"
            : "localhost:\(server.primaryPort)"
    }

    func stop(_ server: DevServer) async {
        stoppingPIDs.insert(server.pid)
        let outcome = await control.terminate(pid: server.pid)
        stoppingPIDs.remove(server.pid)
        if let failure = outcome.failureDescription {
            errorMessage = "Couldn't stop \(server.framework) (PID \(server.pid)): \(failure)"
        } else {
            servers.removeAll { $0.pid == server.pid }
        }
        await refresh()
    }

    func stopAllProjectServers(in root: String? = nil) async {
        let targets = projectServers(in: root)
        guard !targets.isEmpty else { return }
        stoppingPIDs.formUnion(targets.map(\.pid))
        let outcomes = await control.terminateAll(targets.map(\.pid))
        stoppingPIDs.subtract(targets.map(\.pid))

        let failed = targets.filter { outcomes[$0.pid]?.isSuccess == false }
        let stopped = Set(targets.map(\.pid)).subtracting(failed.map(\.pid))
        servers.removeAll { stopped.contains($0.pid) }
        if !failed.isEmpty {
            let names = failed.map { "\($0.framework) (\($0.pid))" }.joined(separator: ", ")
            errorMessage = "Couldn't stop: \(names)"
        }
        await refresh()
    }
}
