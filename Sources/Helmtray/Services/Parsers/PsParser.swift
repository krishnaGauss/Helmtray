import Foundation

/// Memory and full command line for one PID.
struct ProcessDetails: Equatable, Sendable {
    let rssKilobytes: Int
    let command: String
}

/// Parses `ps -o pid= -o rss= -o command= -p <pids>` output.
enum PsParser {
    static func parse(_ output: String) -> [Int32: ProcessDetails] {
        var result: [Int32: ProcessDetails] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            var rest = Substring(line)
            guard let pidToken = nextToken(&rest), let pid = Int32(pidToken),
                  let rssToken = nextToken(&rest), let rss = Int(rssToken)
            else { continue }
            let command = rest.trimmingCharacters(in: .whitespaces)
            result[pid] = ProcessDetails(rssKilobytes: rss, command: command)
        }
        return result
    }

    /// Pops the next whitespace-delimited token, leaving the remainder (spaces intact) in `text`.
    private static func nextToken(_ text: inout Substring) -> Substring? {
        text = text.drop(while: \.isWhitespace)
        guard !text.isEmpty else { return nil }
        let end = text.firstIndex(where: \.isWhitespace) ?? text.endIndex
        let token = text[..<end]
        text = text[end...]
        return token
    }
}
