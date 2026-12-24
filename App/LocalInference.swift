import Foundation
import Metal
import os
#if canImport(MLXLLM)
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

// Only read files already verified by the model store. MLX 3 leaves tokenization
// to the client, so loading a model never needs a Hub download or credentials.
private struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        return LocalTokenizer(base: tokenizer)
    }
}

private struct LocalTokenizer: MLXLMCommon.Tokenizer {
    let base: any Tokenizers.Tokenizer

    var bosToken: String? { base.bosToken }
    var eosToken: String? { base.eosToken }
    var unknownToken: String? { base.unknownToken }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        base.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        base.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        try base.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
    }
}
#endif

enum LocalInference {
    @MainActor static func generate(instructions: String, passages: [String], maxTokens: Int,
                                    enabled: @Sendable () -> Bool = { true }) async throws -> [String] {
        try Task.checkCancellation()
        let model = AISettings.model
        guard let directory = model.installedURL else { throw AIError.missingModel }
        guard LocalModels.shared.active == nil else { throw AIError.busy }
        LocalModels.shared.active = model
        defer { LocalModels.shared.active = nil }
        #if canImport(MLXLLM)
        defer { MLX.Memory.clearCache() }
        do {
            return try await run(model, directory: directory, instructions: instructions, passages: passages,
                                 maxTokens: maxTokens, enabled: enabled)
        } catch {
            try Task.checkCancellation()
            throw (error as? AIError) ?? AIError.unavailable
        }
        #else
        // Standalone editor checks compile the app directly without Swift packages.
        throw AIError.unavailable
        #endif
    }

    #if canImport(MLXLLM)
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "LocalInference")

    private static func run(_ model: LocalModel, directory: URL, instructions: String, passages: [String],
                            maxTokens: Int, enabled: @Sendable () -> Bool) async throws -> [String] {
        guard MTLCreateSystemDefaultDevice() != nil else { throw AIError.unavailable }
        // A model exposed in Files can be moved or deleted while MLX is loading it.
        let snapshot = try await model.inferenceSnapshot(at: directory)
        defer { snapshot.remove() }
        #if os(iOS)
        MLX.Memory.cacheLimit = 16 * 1024 * 1024
        MLX.Memory.clearCache()
        // Metal can return buffers to the OS a little after the previous request finishes.
        for _ in 0..<5 {
            if model.supported { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #else
        MLX.Memory.cacheLimit = 128 * 1024 * 1024
        #endif
        guard model.supported else {
            #if os(iOS)
            let available = os_proc_available_memory()
            log.error("Model load declined. Available bytes \(available), required \(model.mobileLoadBudget)")
            #endif
            throw AIError.memory
        }
        try Task.checkCancellation()
        // Share weights only. Each passage gets its own prompt, iterator and attention cache.
        let context = try await LLMModelFactory.shared.load(from: snapshot.directory, using: LocalTokenizerLoader())
        var results: [String] = []
        for text in passages {
            try Task.checkCancellation()
            guard enabled() else { throw AIError.disabled }
            let result = try await respond(context, model: model, instructions: instructions, text: text,
                                           maxTokens: maxTokens, firstPassage: results.isEmpty)
            results.append(result)
        }
        try Task.checkCancellation()
        guard enabled() else { throw AIError.disabled }
        return results
    }

    private static func respond(_ context: ModelContext, model: LocalModel, instructions: String, text: String,
                                maxTokens: Int, firstPassage: Bool) async throws -> String {
        let input = try await context.processor.prepare(input: UserInput(
            chat: [.system(instructions), .user(text)], additionalContext: ["enable_thinking": false]))
        let prompt = input.text.tokens.size
        #if os(iOS)
        guard prompt <= 6000 else { throw AIError.tooLong }
        MLX.Memory.clearCache()
        let available = os_proc_available_memory()
        let limit = model.mobileOutputLimit(availableAfterLoad: available, prompt: prompt,
                                            requested: maxTokens, firstPassage: firstPassage)
        guard limit > 0 else {
            log.error("Prompt exceeds the memory budget. Available bytes after loading \(available)")
            throw AIError.memory
        }
        let prefillStepSize = 32
        #else
        guard prompt <= 22000 else { throw AIError.tooLong }
        let limit = maxTokens
        let prefillStepSize = 256
        #endif
        try Task.checkCancellation()
        let iterator = try TokenIterator(input: input, model: context.model, parameters: .init(
            maxTokens: limit, temperature: 0, prefill: .init(stepSize: prefillStepSize)))
        let (stream, task) = MLXLMCommon.generateTask(promptTokenCount: prompt, modelConfiguration: context.configuration,
                                                       tokenizer: context.tokenizer, iterator: iterator)
        var output = ""
        var complete = false
        for await event in stream {
            if Task.isCancelled { break }
            switch event {
            case .chunk(let chunk): output += chunk
            case .reasoning, .steering: continue
            case .info(let info): if case .stop = info.stopReason { complete = true }
            case .toolCall, .rejectedToolCall:
                task.cancel()
                await task.value
                throw AIError.incomplete
            }
        }
        if Task.isCancelled { task.cancel() }
        await task.value
        try Task.checkCancellation()
        guard complete else {
            if limit < maxTokens {
                log.error("Generation reached the memory budget of \(limit) output tokens")
                throw AIError.memory
            }
            throw AIError.incomplete
        }
        if let end = output.range(of: "</think>", options: .backwards) {
            output = String(output[end.upperBound...])
        }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty, !output.contains("<think>") else { throw AIError.incomplete }
        return output
    }
    #endif
}
