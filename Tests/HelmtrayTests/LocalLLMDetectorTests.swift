import Foundation
import Testing
@testable import Helmtray

@Suite("Local LLM detection")
struct LocalLLMDetectorTests {
    @Test("Ollama: loaded models with context_length, defaulting to 4096")
    func ollama() {
        let json = """
        {"models":[
          {"name":"llama3.2:latest","model":"llama3.2:latest","size":3338801804,"context_length":32768,
           "details":{"family":"llama"},"expires_at":"2026-11-29T12:00:00Z"},
          {"name":"qwen3:8b","model":"qwen3:8b","size":5200000000}
        ]}
        """
        let models = LocalLLMDetectorService.parseOllama(Data(json.utf8))
        #expect(models.count == 2)
        #expect(models[0].id == "ollama:llama3.2:latest")
        #expect(models[0].contextWindow == 32_768)
        #expect(models[0].name == "Ollama · llama3.2:latest (32K)")
        #expect(models[0].provider == .ollama)
        #expect(models[0].isLocal)
        #expect(models[1].contextWindow == 4_096)
        #expect(models[1].name == "Ollama · qwen3:8b (4K)")
    }

    @Test("Ollama: nothing loaded")
    func ollamaEmpty() {
        #expect(LocalLLMDetectorService.parseOllama(Data(#"{"models":[]}"#.utf8)).isEmpty)
    }

    @Test("LM Studio: loaded_context_length wins over max_context_length")
    func lmStudio() {
        let json = """
        {"object":"list","data":[
          {"id":"qwen2.5-7b-instruct","object":"model","type":"llm","publisher":"lmstudio-community",
           "arch":"qwen2","state":"loaded","max_context_length":131072,"loaded_context_length":8192},
          {"id":"gemma-3-12b","type":"vlm","state":"loaded","max_context_length":32768},
          {"id":"llama-3.1-8b","type":"llm","state":"not-loaded","max_context_length":131072},
          {"id":"nomic-embed-text","type":"embeddings","state":"loaded","max_context_length":2048,
           "loaded_context_length":2048}
        ]}
        """
        let models = LocalLLMDetectorService.parseLMStudio(Data(json.utf8))
        #expect(models.map(\.id) == ["lmstudio:qwen2.5-7b-instruct", "lmstudio:gemma-3-12b"])
        #expect(models[0].contextWindow == 8_192) // the RAM allocation, not the architectural 128K
        #expect(models[0].contextWindow != 131_072)
        #expect(models[0].name == "LM Studio · qwen2.5-7b-instruct (8K)")
        #expect(models[1].contextWindow == 32_768) // no loaded length reported → max
    }

    @Test("llama.cpp: default_generation_settings.n_ctx")
    func llamaCpp() {
        let json = """
        {"default_generation_settings":{"n_ctx":16384,"temperature":0.8},"total_slots":1,
         "model_path":"/models/mistral.gguf"}
        """
        let models = LocalLLMDetectorService.parseLlamaCpp(Data(json.utf8))
        #expect(models.count == 1)
        #expect(models[0].contextWindow == 16_384)
        #expect(models[0].name == "llama.cpp (16K)")
        #expect(models[0].provider == .llamaCpp)
    }

    @Test("Unrelated or malformed responses are ignored silently")
    func garbage() {
        let html = Data("<html>Vite dev server</html>".utf8)
        #expect(LocalLLMDetectorService.parseOllama(html).isEmpty)
        #expect(LocalLLMDetectorService.parseLMStudio(html).isEmpty)
        #expect(LocalLLMDetectorService.parseLlamaCpp(html).isEmpty)
        #expect(LocalLLMDetectorService.parseLlamaCpp(Data(#"{"ok":true}"#.utf8)).isEmpty)
    }

    @Test("Detection finishes quickly when no runner is listening")
    func noRunners() async {
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            _ = await LocalLLMDetectorService().detectLoadedModels()
        }
        #expect(elapsed < .seconds(2))
    }
}

@Suite("Model catalog")
struct ModelCatalogTests {
    static let bundledURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Helmtray/Resources/models.json")

    @Test("Bundled catalog decodes every preset")
    func bundled() throws {
        let service = ModelCatalogService(bundledURL: Self.bundledURL, overrideURL: nil)
        let models = service.cloudModels()
        #expect(models.count == 13)
        let sonnet = try #require(models.first { $0.id == ModelCatalogService.defaultModelID })
        #expect(sonnet.name == "Claude Sonnet 5.5")
        #expect(sonnet.pillTitle == "Sonnet 5.5")
        #expect(sonnet.contextWindow == 1_000_000)
        #expect(models.first { $0.name == "Claude Sonnet 4.6 (200K)" }?.contextWindow == 200_000)
        #expect(models.first { $0.name == "GPT-6.1 Sol / Codex" }?.contextWindow == 500_000)
        #expect(models.first { $0.name == "Gemini 3.5 Flash-Lite" }?.contextWindow == 1_048_576)
        #expect(Set(models.map(\.provider)) == [.anthropic, .openai, .google])
    }

    @Test("User override replaces by id and appends new models; bad files are skipped")
    func override() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helmtray-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let overrideURL = directory.appendingPathComponent("models.json")
        try Data("""
        [{"id":"claude-sonnet-5-5","name":"Sonnet (team)","provider":"anthropic","contextWindow":500000},
         {"id":"internal-7b","name":"Internal 7B","provider":"acme","contextWindow":65536,"inputPricePerMillion":0.1}]
        """.utf8).write(to: overrideURL)

        let models = ModelCatalogService(bundledURL: Self.bundledURL, overrideURL: overrideURL).cloudModels()
        #expect(models.count == 14)
        #expect(models.first { $0.id == "claude-sonnet-5-5" }?.contextWindow == 500_000)
        let added = try #require(models.last)
        #expect(added.provider == .other)
        #expect(added.inputPricePerMillion == 0.1)

        try Data("not json".utf8).write(to: overrideURL)
        #expect(ModelCatalogService(bundledURL: Self.bundledURL, overrideURL: overrideURL).cloudModels().count == 13)
    }

    @Test("Missing bundle falls back to the default model instead of crashing")
    func fallback() {
        let models = ModelCatalogService(bundledURL: nil, overrideURL: nil).cloudModels()
        #expect(models.map(\.id) == [ModelCatalogService.defaultModelID])
    }

    @Test("Custom windows round-trip through their id")
    func custom() {
        let custom = AIModelProfile.custom(contextWindow: 128_000)
        #expect(custom.id == "custom:128000")
        #expect(AIModelProfile.custom(id: custom.id) == custom)
        #expect(AIModelProfile.custom(id: "custom:abc") == nil)
        #expect(AIModelProfile.custom(id: "claude-sonnet-5-5") == nil)
    }
}
