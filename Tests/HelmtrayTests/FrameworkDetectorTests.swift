import Testing
@testable import Helmtray

@Suite("Framework detection")
struct FrameworkDetectorTests {
    @Test("Maps commands to clean labels", arguments: [
        ("node", "/usr/local/bin/node /app/node_modules/.bin/next dev", "Next.js"),
        ("next-serv", "next-server (v14.2.3)", "Next.js"),
        ("node", "node /app/node_modules/vite/bin/vite.js --port 5173", "Vite"),
        ("node", "node /app/node_modules/.bin/vite", "Vite"),
        ("Python", "/usr/bin/python3 -m uvicorn main:app --reload", "FastAPI"),
        ("fastapi", "/venv/bin/python /venv/bin/fastapi dev main.py", "FastAPI"),
        ("Python", "python manage.py runserver 8000", "Django"),
        ("Python", "python -m flask run", "Flask"),
        ("postgres", "/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16", "Postgres"),
        ("redis-ser", "/opt/homebrew/opt/redis/bin/redis-server 127.0.0.1:6379", "Redis"),
        ("ruby", "puma 6.4.0 (tcp://localhost:3000) [app]", "Rails"),
        ("node", "/usr/local/bin/node server.js", "Node.js"),
        ("Python", "/usr/bin/python3 -m http.server 8765", "Python"),
        ("python3.1", "/opt/homebrew/bin/python3.12 app.py", "Python"),
        ("bun", "/Users/dev/.bun/bin/bun run dev", "Bun"),
    ])
    func labels(processName: String, command: String, expected: String) {
        #expect(FrameworkDetector.label(processName: processName, command: command) == expected)
    }

    @Test("Folder names containing a framework word don't false-positive")
    func noFalsePositiveFromFolder() {
        let label = FrameworkDetector.label(
            processName: "node",
            command: "node /Users/dev/vite-playground/server.js"
        )
        #expect(label == "Node.js")
    }

    @Test("Unknown app bundles fall back to the bundle name")
    func appBundleFallback() {
        let label = FrameworkDetector.label(
            processName: "ControlCe",
            command: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        )
        #expect(label == "ControlCenter")
    }

    @Test("Unknown binaries fall back to the executable basename")
    func basenameFallback() {
        #expect(FrameworkDetector.label(processName: "rapportd", command: "/usr/libexec/rapportd") == "rapportd")
        #expect(FrameworkDetector.label(processName: "mystery", command: "") == "mystery")
    }

    @Test("Databases are not HTTP")
    func httpFlag() {
        #expect(!FrameworkDetector.isHTTP(label: "Postgres"))
        #expect(!FrameworkDetector.isHTTP(label: "Redis"))
        #expect(FrameworkDetector.isHTTP(label: "Vite"))
    }
}
