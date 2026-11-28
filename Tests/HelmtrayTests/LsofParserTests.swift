import Testing
@testable import Helmtray

@Suite("lsof parsing")
struct LsofParserTests {
    /// Captured from `lsof -iTCP -sTCP:LISTEN -nP -F pcn` on macOS 15, plus IPv6 / dev entries.
    static let listenFixture = """
    p567
    cControlCenter
    f8
    n*:7000
    f9
    n*:7000
    f10
    n*:5000
    f11
    n*:5000
    p584
    crapportd
    f8
    n*:53836
    p4242
    cnode
    f21
    n127.0.0.1:3000
    f22
    n[::1]:3000
    f23
    n[::1]:24678
    p9001
    cpostgres
    f7
    n[::1]:5432
    f8
    n127.0.0.1:5432
    """

    @Test("Groups ports by PID and collapses IPv4/IPv6 duplicates")
    func parsesListening() {
        let result = LsofParser.parseListening(Self.listenFixture)
        #expect(result.map(\.pid) == [567, 584, 4242, 9001])
        #expect(result[0] == ListeningProcess(pid: 567, name: "ControlCenter", ports: [5000, 7000]))
        #expect(result[2].ports == [3000, 24678])
        #expect(result[3].ports == [5432])
        #expect(result[3].name == "postgres")
    }

    @Test("Empty output (lsof exit 1, nothing listening) yields no processes")
    func emptyOutput() {
        #expect(LsofParser.parseListening("").isEmpty)
        #expect(LsofParser.parseListening("\n\n").isEmpty)
    }

    @Test("PIDs with no parseable port are dropped")
    func dropsPortless() {
        let output = "p12\ncweird\nf3\nn*:*\np13\ncok\nn*:8080\n"
        let result = LsofParser.parseListening(output)
        #expect(result.map(\.pid) == [13])
    }

    @Test("Port extraction", arguments: [
        ("*:3000", 3000),
        ("127.0.0.1:5432", 5432),
        ("[::1]:8080", 8080),
        ("[fe80::1%lo0]:631", 631),
        ("127.0.0.1:3000->127.0.0.1:61234", 3000),
    ])
    func portExtraction(address: String, expected: Int) {
        #expect(LsofParser.port(fromAddress: address) == expected)
    }

    @Test("Invalid addresses give nil", arguments: ["*:*", "nonsense", "host:99999", "host:0", ""])
    func invalidPort(address: String) {
        #expect(LsofParser.port(fromAddress: address) == nil)
    }

    @Test("Parses cwd output from `lsof -a -p … -d cwd -Fpn`")
    func parsesWorkingDirectories() {
        let output = """
        p567
        fcwd
        n/
        p4242
        fcwd
        n/Users/dev/Code/My App/web
        p9001
        fcwd
        n/opt/homebrew/var/postgresql@16
        """
        let result = LsofParser.parseWorkingDirectories(output)
        #expect(result == [
            567: "/",
            4242: "/Users/dev/Code/My App/web",
            9001: "/opt/homebrew/var/postgresql@16",
        ])
    }

    @Test("Ignores non-cwd descriptors in cwd output")
    func ignoresOtherDescriptors() {
        let output = "p1\nftxt\nn/usr/bin/node\nfcwd\nn/work\n"
        #expect(LsofParser.parseWorkingDirectories(output) == [1: "/work"])
    }
}

@Suite("ps parsing")
struct PsParserTests {
    @Test("Parses pid, rss and command with spaces")
    func parsesLines() {
        let output = """
          567  81168 /System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter
         4242 204800 /usr/local/bin/node /Users/dev/My App/node_modules/.bin/next dev -p 3000
        """
        let result = PsParser.parse(output)
        #expect(result[567] == ProcessDetails(
            rssKilobytes: 81168,
            command: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        ))
        #expect(result[4242]?.command == "/usr/local/bin/node /Users/dev/My App/node_modules/.bin/next dev -p 3000")
        #expect(result[4242]?.rssKilobytes == 204_800)
    }

    @Test("Skips malformed lines")
    func skipsMalformed() {
        let result = PsParser.parse("garbage\n  12\n  13 abc cmd\n  14 100 ok\n")
        #expect(result.keys.sorted() == [14])
    }
}
