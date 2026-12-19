import Foundation
import Metal
#if canImport(MLXLLM)
import MLX
import MLXLLM
import MLXLMCommon
#endif
import os

enum LocalInference {
    @MainActor static func generate(instructions: String, text: String, maxTokens: Int) async throws -> String {
        let model = AISettings.model
        guard let directory = model.installedURL else { throw AIError.missingModel }
        guard model.supported else { throw AIError.memory }
        guard LocalModels.shared.active == nil else { throw AIError.busy }
        LocalModels.shared.active = model
        defer { LocalModels.shared.active = nil }
        do {
            return try await run(model, directory: directory, instructions: instructions, text: text, maxTokens: maxTokens)
        } catch {
            try Task.checkCancellation()
            throw (error as? AIError) ?? AIError.unavailable
        }
    }

    private static func run(_ model: LocalModel, directory: URL, instructions: String,
                            text: String, maxTokens: Int) async throws -> String {
        #if canImport(MLXLLM)
        guard MTLCreateSystemDefaultDevice() != nil else { throw AIError.unavailable }
        #if os(iOS)
        guard os_proc_available_memory() > Int(model.size) + 1_200_000_000 else { throw AIError.memory }
        let inputLimit = 6000
        #else
        let inputLimit = 22000
        #endif
        try Task.checkCancellation()
        MLX.Memory.cacheLimit = 128 * 1024 * 1024
        defer { MLX.Memory.clearCache() }
        let container = try await LLMModelFactory.shared.loadContainer(configuration: ModelConfiguration(directory: directory))
        guard await container.encode(instructions + text).count <= inputLimit else { throw AIError.tooLong }
        try Task.checkCancellation()
        let session = ChatSession(container, instructions: instructions,
                                  generateParameters: .init(maxTokens: maxTokens, temperature: 0, prefillStepSize: 256),
                                  additionalContext: ["enable_thinking": false])
        var output = ""
        var complete = false
        for try await event in session.streamDetails(to: text, images: [], videos: []) {
            if Task.isCancelled { break }
            switch event {
            case .chunk(let chunk): output += chunk
            case .info(let info): if case .stop = info.stopReason { complete = true }
            case .toolCall: throw AIError.incomplete
            }
        }
        await session.synchronize()
        try Task.checkCancellation()
        guard complete else { throw AIError.incomplete }
        if let end = output.range(of: "</think>", options: .backwards) {
            output = String(output[end.upperBound...])
        }
        guard !output.contains("<think>") else { throw AIError.incomplete }
        return output
        #else
        // Standalone editor checks compile the app directly without Swift packages.
        throw AIError.unavailable
        #endif
    }
}
