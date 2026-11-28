import Foundation
import Testing
@testable import Helmtray

@MainActor
@Suite("Servers view model")
struct ServersViewModelTests {
    let shopWeb = DevServer.fixture(pid: 10, ports: [3000], framework: "Next.js", projectRoot: "/code/shop")
    let shopAPI = DevServer.fixture(pid: 11, ports: [8000], framework: "FastAPI", projectRoot: "/code/shop",
                                    worktreeRoot: "/code/shop-api-fix")
    let blog = DevServer.fixture(pid: 12, ports: [4321], framework: "Astro", projectRoot: "/code/blog")
    let postgres = DevServer.fixture(pid: 13, ports: [5432], framework: "Postgres")

    private func makeViewModel(
        control: FakeProcessControl = FakeProcessControl(),
        system: FakeSystemActions = FakeSystemActions()
    ) async -> (ServersViewModel, FakeScanner) {
        let scanner = FakeScanner([postgres, shopAPI, blog, shopWeb])
        let viewModel = ServersViewModel(scanner: scanner, control: control, system: system)
        await viewModel.refresh()
        return (viewModel, scanner)
    }

    @Test("Groups by project root (worktrees join their main repo) and sorts")
    func grouping() async {
        let (viewModel, _) = await makeViewModel()
        let sections = viewModel.sections(query: "")
        #expect(sections.projects.map(\.name) == ["blog", "shop"])
        #expect(sections.projects[1].servers.map(\.pid) == [10, 11])
        #expect(sections.other.map(\.pid) == [13])
        #expect(viewModel.hasLoaded)
    }

    @Test("Filters across framework, port and location", arguments: [
        ("next", [10]), (":5432", [13]), ("api-fix", [11]), ("ASTRO", [12]), ("", [10, 11, 12, 13]),
    ])
    func filtering(query: String, expected: [Int32]) async {
        let (viewModel, _) = await makeViewModel()
        #expect(viewModel.filtered(query: query).map(\.pid).sorted() == expected)
    }

    @Test("Stop All only targets servers inside Git projects")
    func stopAllScope() async {
        let control = FakeProcessControl()
        let (viewModel, scanner) = await makeViewModel(control: control)
        scanner.set(.success([postgres]))

        await viewModel.stopAllProjectServers()
        #expect(control.terminatedPIDs == [10, 11, 12])
        #expect(viewModel.servers.map(\.pid) == [13])
        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.stoppingPIDs.isEmpty)
    }

    @Test("Failed stop surfaces an error message")
    func stopFailure() async {
        let control = FakeProcessControl(outcomes: [13: .permissionDenied])
        let (viewModel, _) = await makeViewModel(control: control)

        await viewModel.stop(postgres)
        #expect(control.terminatedPIDs == [13])
        #expect(viewModel.errorMessage?.contains("Permission denied") == true)
    }

    @Test("Project RAM total ignores other ports")
    func ramTotal() async {
        let (viewModel, _) = await makeViewModel()
        #expect(viewModel.projectServers.count == 3)
        #expect(viewModel.projectRSSKilobytes == 3 * 10_240)
    }

    @Test("Open and Copy use HTTP URLs, except for databases")
    func openAndCopy() async {
        let system = FakeSystemActions()
        let (viewModel, _) = await makeViewModel(system: system)

        viewModel.open(shopWeb)
        viewModel.copyAddress(shopWeb)
        viewModel.copyAddress(postgres)
        #expect(system.openedURLs == [URL(string: "http://localhost:3000")!])
        #expect(system.copied == ["http://localhost:3000", "localhost:5432"])
    }

    @Test("Scan failure keeps last results and reports the error")
    func scanFailure() async {
        let (viewModel, scanner) = await makeViewModel()
        scanner.set(.failure(.timedOut))
        await viewModel.refresh()
        #expect(viewModel.servers.count == 4)
        #expect(viewModel.errorMessage?.contains("timed out") == true)
    }

    @Test("Memory formatting", arguments: [(512, "0.5 MB"), (10_240, "10 MB"), (204_800, "200 MB"), (2_097_152, "2.0 GB")])
    func memoryFormatting(kilobytes: Int, expected: String) {
        #expect(DevServer.formatMemory(kilobytes: kilobytes) == expected)
    }
}
