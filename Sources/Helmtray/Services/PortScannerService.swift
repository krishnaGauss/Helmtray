import Foundation

/// Detects local processes listening on TCP ports.
protocol PortScanning: Sendable {
    func scan() async throws -> [DevServer]
}

enum PortScanError: Error, LocalizedError {
    case timedOut

    var errorDescription: String? { "Port scan timed out" }
}

/// `lsof`/`ps` based scanner. Runs as an actor so all process work stays off the main thread;
/// three subprocesses per scan regardless of how many servers are running.
actor PortScannerService: PortScanning {
    static let lsofPath = "/usr/sbin/lsof"
    static let psPath = "/bin/ps"
    static let maxCommandLength = 400

    private let shell: any ShellRunning
    private let locateRepo: @Sendable (String) -> RepoLocation?
    private let canonicalize: @Sendable (String) -> String
    private let excludedPIDs: Set<Int32>

    private var repoCache: [String: RepoLocation?] = [:]
    private var scansSinceCacheReset = 0
    /// Re-check `.git` lookups periodically so a fresh `git init` is picked up.
    private let cacheLifetimeInScans = 20

    init(
        shell: any ShellRunning = ShellRunner(),
        excludedPIDs: Set<Int32> = [ProcessInfo.processInfo.processIdentifier],
        locateRepo: @escaping @Sendable (String) -> RepoLocation? = { RepoLocator.locate(from: $0) },
        canonicalize: @escaping @Sendable (String) -> String = Paths.canonical
    ) {
        self.shell = shell
        self.excludedPIDs = excludedPIDs
        self.locateRepo = locateRepo
        self.canonicalize = canonicalize
    }

    func scan() async throws -> [DevServer] {
        let listing = try await shell.run(Self.lsofPath, ["-iTCP", "-sTCP:LISTEN", "-nP", "-F", "pcn"])
        if listing.timedOut { throw PortScanError.timedOut }

        let listeners = LsofParser.parseListening(listing.stdout)
            .filter { !excludedPIDs.contains($0.pid) }
        guard !listeners.isEmpty else { return [] }

        let pidList = listeners.map { String($0.pid) }.joined(separator: ",")
        async let psOutput = shell.run(Self.psPath, ["-o", "pid=", "-o", "rss=", "-o", "command=", "-p", pidList])
        async let cwdOutput = shell.run(Self.lsofPath, ["-a", "-p", pidList, "-d", "cwd", "-Fpn"])

        let details = PsParser.parse((try? await psOutput)?.stdout ?? "")
        let cwds = LsofParser.parseWorkingDirectories((try? await cwdOutput)?.stdout ?? "")
            .mapValues(canonicalize)

        resetCacheIfStale()
        return listeners.map { listener in
            makeServer(listener, details: details[listener.pid], cwd: cwds[listener.pid])
        }
    }

    private func makeServer(_ listener: ListeningProcess, details: ProcessDetails?, cwd: String?) -> DevServer {
        let command = String((details?.command ?? listener.name).prefix(Self.maxCommandLength))
        let location = cwd.flatMap(repoLocation(for:))
        return DevServer(
            pid: listener.pid,
            ports: listener.ports.sorted(),
            processName: listener.name,
            command: command,
            framework: FrameworkDetector.label(processName: listener.name, command: command),
            rssKilobytes: details?.rssKilobytes ?? 0,
            workingDirectory: cwd,
            worktreeRoot: location?.worktreeRoot,
            projectRoot: location?.projectRoot
        )
    }

    private func repoLocation(for cwd: String) -> RepoLocation? {
        if let cached = repoCache[cwd] { return cached }
        let location = locateRepo(cwd)
        repoCache[cwd] = location
        return location
    }

    private func resetCacheIfStale() {
        scansSinceCacheReset += 1
        if scansSinceCacheReset >= cacheLifetimeInScans {
            repoCache.removeAll(keepingCapacity: true)
            scansSinceCacheReset = 0
        }
    }
}
