import Foundation

/// Maps raw process names / command lines to clean framework labels.
enum FrameworkDetector {
    private struct Rule {
        let label: String
        /// Exact token matches (after stripping file extensions).
        let tokens: Set<String>
        /// Token prefix matches, e.g. `python` matches `python3.12`.
        var prefixes: [String] = []
    }

    /// Ordered most-specific first: frameworks before the runtimes that host them.
    private static let rules: [Rule] = [
        Rule(label: "Next.js", tokens: ["next", "next-server", "next-router-worker"]),
        Rule(label: "Nuxt", tokens: ["nuxt", "nuxi"]),
        Rule(label: "Astro", tokens: ["astro"]),
        Rule(label: "Remix", tokens: ["remix", "remix-serve"]),
        Rule(label: "SvelteKit", tokens: ["svelte-kit"]),
        Rule(label: "Vite", tokens: ["vite"]),
        Rule(label: "Storybook", tokens: ["storybook", "start-storybook"]),
        Rule(label: "Webpack", tokens: ["webpack", "webpack-dev-server"]),
        Rule(label: "Expo", tokens: ["expo"]),
        Rule(label: "FastAPI", tokens: ["uvicorn", "fastapi"]),
        Rule(label: "Gunicorn", tokens: ["gunicorn"]),
        Rule(label: "Django", tokens: ["runserver", "django-admin"]),
        Rule(label: "Flask", tokens: ["flask"]),
        Rule(label: "Rails", tokens: ["rails", "puma"]),
        Rule(label: "Phoenix", tokens: ["phx.server"]),
        Rule(label: "Postgres", tokens: ["postgres", "postmaster"]),
        Rule(label: "Redis", tokens: ["redis-server"]),
        Rule(label: "MySQL", tokens: ["mysqld"]),
        Rule(label: "MongoDB", tokens: ["mongod"]),
        Rule(label: "Ollama", tokens: ["ollama"]),
        Rule(label: "Docker", tokens: ["com.docker.backend", "vpnkit-bridge", "docker-proxy"]),
        Rule(label: "Bun", tokens: ["bun"]),
        Rule(label: "Deno", tokens: ["deno"]),
        Rule(label: "Node.js", tokens: ["node", "nodejs"]),
        Rule(label: "Python", tokens: [], prefixes: ["python"]),
        Rule(label: "Ruby", tokens: ["ruby"]),
        Rule(label: "Java", tokens: ["java"]),
    ]

    /// Labels for servers that do not speak HTTP (no "Open in browser").
    static let nonHTTPLabels: Set<String> = ["Postgres", "Redis", "MySQL", "MongoDB"]

    private static let strippedExtensions = [".js", ".mjs", ".cjs", ".ts", ".py", ".rb", ".exe"]

    static func label(processName: String, command: String) -> String {
        let tokens = tokenize(command) + tokenize(processName)
        for rule in rules where tokens.contains(where: { matches($0, rule) }) {
            return rule.label
        }
        return fallbackLabel(processName: processName, command: command)
    }

    static func isHTTP(label: String) -> Bool {
        !nonHTTPLabels.contains(label)
    }

    static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "=" || $0 == "@" })
            .map { token in
                var base = String(token)
                for ext in strippedExtensions where base.hasSuffix(ext) {
                    base.removeLast(ext.count)
                    break
                }
                return base
            }
            .filter { !$0.isEmpty }
    }

    private static func matches(_ token: String, _ rule: Rule) -> Bool {
        rule.tokens.contains(token) || rule.prefixes.contains(where: token.hasPrefix)
    }

    /// App bundle name for `.app` binaries, else the executable's basename.
    static func fallbackLabel(processName: String, command: String) -> String {
        if let range = command.range(of: ".app/Contents/MacOS/") {
            let bundlePath = command[..<range.lowerBound]
            if let name = bundlePath.split(separator: "/").last, !name.isEmpty {
                return String(name)
            }
        }
        if let first = command.split(separator: " ").first,
           let base = first.split(separator: "/").last, !base.isEmpty {
            return String(base)
        }
        return processName.isEmpty ? "Unknown" : processName
    }
}
