import Foundation

/// The models MacAIMagic knows, read from models.json (shared with tools/download_model.sh).
struct ModelFile: Codable, Hashable {
    let local: String
    let size: UInt64
    let sha256: String
    let url: String
    /// [no, count]: a shard published on its own, whose header gets its place in the set after download
    let stamp: [Int]?
}

struct ModelInfo: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let family: String
    let summary: String
    let vision: String?
    let files: [ModelFile]
    /// Multi-token prediction head for speculative decoding: in a separate file (Qwen) or inside the model (GLM).
    let draft: ModelFile?
    let mtp: String?
    /// Measured from the GGUF headers: what stays in memory while it runs (dense weights + experts, not DeepSeek's
    /// Engram tables, which come from the SSD), and the dense part of that, which always goes on the GPU.
    let memory: UInt64?
    let dense: UInt64?
    /// Writing speed in tokens/s when it streams on a 32 GB Mac (measured on an M3 Max with 32 GB of memory left).
    let speedOn32GB: String?
    /// false: never the recommendation (the uncensored Heretic is a choice, not a default).
    let recommend: Bool?
    /// Splash can run it (a second engine, on an M3 or newer): its DFlash2 draft. Nil: only MacAIMagic's own engine.
    let splash: SplashInfo?
    /// Only Splash reads this model's images: the own engine does not know its vision file (Glimmer 1.5's came to llama.cpp
    /// after b12828) and would not start with it, so there it runs on text alone.
    let visionOnSplashOnly: Bool?

    var totalSize: UInt64 { files.reduce(0) { $0 + $1.size } }
    var isDeepSeek: Bool { family == "deepseek" }
    var hasMTP: Bool { mtp == "builtin" || mtp == "file" }
    /// No routed experts: every token reads all the weights, so nothing can stay behind on the SSD for long.
    var isPlain: Bool { dense != nil && dense == memory }
    var shortName: String { name.components(separatedBy: " ").first ?? name }
}

/// What Splash needs beside the model: its trained DFlash2 draft, a folder (`dflash2/` in the model's folder) of files
/// pinned to one commit of the maker's repository.
struct SplashInfo: Codable, Hashable {
    let draft: [ModelFile]
    /// How Splash keeps the conversation in memory (`--kv-format`); nil: its own default, 8 bit. "bf16" for a model chosen for
    /// its full precision, at twice the memory.
    let kvFormat: String?
    var draftSize: UInt64 { draft.reduce(0) { $0 + $1.size } }
}

/// An engine that is downloaded when the user asks for it, pinned to the version MacAIMagic was tested with.
struct EngineDownload: Codable, Hashable {
    let id: String
    let version: String
    let url: String
    let size: UInt64
    let sha256: String
}

/// A voice for reading aloud, downloaded when the user asks for it (SuperVoice).
struct VoiceDownload: Codable, Hashable {
    let id: String
    let name: String
    let files: [ModelFile]
    var size: UInt64 { files.reduce(0) { $0 + $1.size } }
}

/// A model that turns speech into text or tells speakers apart (Gesprekkenbibliotheek), downloaded when the user asks for it.
struct SpeechDownload: Codable, Hashable {
    let id: String
    let name: String
    let maker: String
    let licence: String
    let page: String
    /// The version FluidAudio insists on finding written beside the files.
    var revision: String? = nil
    let files: [ModelFile]
    var size: UInt64 { files.reduce(0) { $0 + $1.size } }
}

struct VisionInfo: Codable, Hashable {
    let id: String
    let local: String
    let size: UInt64
    let sha256: String
    let url: String
}

struct ModelCatalog: Codable {
    let models: [ModelInfo]
    let vision: [VisionInfo]
    /// The models that make images, on a page of their own: their files in the order the image engine takes them (the image
    /// model, the text model, the decoder). `models` is what can chat.
    var images: [ModelInfo] = []
    /// Engines downloaded on request (Splash).
    var engines: [EngineDownload] = []
    /// Voices downloaded on request.
    var voices: [VoiceDownload] = []
    /// The speech models of the Gesprekkenbibliotheek.
    var speech: [SpeechDownload] = []
    var all: [ModelInfo] { models + images }

    init(models: [ModelInfo], vision: [VisionInfo], images: [ModelInfo] = [], engines: [EngineDownload] = []) {
        self.models = models
        self.vision = vision
        self.images = images
        self.engines = engines
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decode([ModelInfo].self, forKey: .models)
        vision = try c.decode([VisionInfo].self, forKey: .vision)
        images = try c.decodeIfPresent([ModelInfo].self, forKey: .images) ?? []
        engines = try c.decodeIfPresent([EngineDownload].self, forKey: .engines) ?? []
        voices = try c.decodeIfPresent([VoiceDownload].self, forKey: .voices) ?? []
        speech = try c.decodeIfPresent([SpeechDownload].self, forKey: .speech) ?? []
    }

    static let shared: ModelCatalog = {
        guard let url = Paths.manifest, let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(ModelCatalog.self, from: data) else {
            return ModelCatalog(models: [], vision: [])
        }
        return catalog
    }()

    func model(_ id: String) -> ModelInfo? { all.first { $0.id == id } }
    func vision(for model: ModelInfo) -> VisionInfo? { vision.first { $0.id == model.vision } }
    func engine(_ id: String) -> EngineDownload? { engines.first { $0.id == id } }
}
