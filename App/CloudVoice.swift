import Foundation
import NotesCore

enum CloudVoice {
    static let instructions = """
    You are the editing assistant inside a personal notes app. Turn a raw voice transcript into a clear, usable Markdown note in the language spoken. Distinguish direct formatting directions from literal note content: execute requested note formatting, and preserve quoted or discussed instructions as content. Respect explicitly dictated note titles.
    \(VoiceNoteBlock.formattingInstructions)
    Remove pauses, filler, false starts and accidental repetition. Respect explicit self-corrections. Preserve names, exact numbers, dates, links, tasks, decisions and uncertainty. Do not invent missing facts or translate the note. Use a short H1 title, followed by the body. Use short paragraphs, bullets for lists and unchecked checkboxes for explicit action items where useful. Return only the Markdown note.
    """

    enum Failure: LocalizedError {
        case unauthorized, quota, unavailable, empty, tooLarge
        case creditBalance, organizationBudget, projectBudget, keyBudget, rateLimit, unknownLimit

        var errorDescription: String? {
            switch self {
            case .unauthorized: "Check your OpenAI credentials in Settings."
            case .quota: "OpenAI usage limit reached. Your original text is preserved."
            case .creditBalance: "The OpenAI API credit balance is exhausted."
            case .organizationBudget: "The OpenAI organization reached its spending limit."
            case .projectBudget: "The OpenAI project reached its spending limit."
            case .keyBudget: "This OpenAI API key reached its spending limit."
            case .rateLimit: "OpenAI reached a request or token limit. Try again later."
            case .unknownLimit: "OpenAI declined the request (HTTP 429). Check API limits and billing."
            case .unavailable: "OpenAI couldn’t process the text right now."
            case .empty: "OpenAI returned no text. Your original text is preserved."
            case .tooLarge: "The recording exceeds 25 MB. Use transcription on this device."
            }
        }
    }

    private struct Request: Encodable {
        struct Message: Encodable {
            let role = "user"
            let content: String
        }
        struct Reasoning: Encodable { let effort: VoiceReasoningEffort }
        let model: String
        let instructions: String
        let input: [Message]
        let reasoning: Reasoning
        let store = false
    }

    struct Response: Decodable {
        struct Item: Decodable {
            struct Part: Decodable { let type: String; let text: String? }
            let type: String
            let content: [Part]?
        }
        let status: String
        let output: [Item]

        var text: String {
            output.filter { $0.type == "message" }.flatMap { $0.content ?? [] }
                .filter { $0.type == "output_text" }.compactMap(\.text).joined(separator: "\n")
        }
    }

    static func format(_ transcript: String, token: String, model: String,
                       effort: VoiceReasoningEffort, instructions: String = CloudVoice.instructions, session: URLSession = .shared) async throws -> String {
        var request = authorized("responses", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(
            model: model, instructions: instructions, input: [Request.Message(content: transcript)],
            reasoning: .init(effort: effort)
        ))
        let (data, response) = try await session.data(for: request)
        try validate(response, data: data)
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard result.status == "completed" else { throw Failure.unavailable }
        return try nonempty(result.text)
    }

    static func command(_ input: String, key: String, model: String, effort: VoiceReasoningEffort,
                        session: URLSession = .shared) async throws -> VoiceCommand {
        let nullableID: [String: Any] = ["type": ["string", "null"]]
        let blockProperties: [String: Any] = [
            "kind": ["type": "string", "enum": ["paragraph", "heading", "bullet", "numbered", "checklist", "quote", "code"]],
            "text": ["type": "string"], "checked": ["type": ["boolean", "null"]],
            "level": ["type": ["integer", "null"]],
        ]
        let properties: [String: Any] = [
            "kind": ["type": "string", "enum": ["create_note", "add_task", "append_note", "create_folder", "create_board", "clarify"]],
            "title": ["type": "string"], "body": ["type": "string"],
            "folderID": nullableID, "noteID": nullableID, "laneID": nullableID,
            "question": ["type": ["string", "null"]],
            "blocks": ["type": ["array", "null"], "items": ["type": "object", "additionalProperties": false,
                "properties": blockProperties, "required": blockProperties.keys.sorted()]],
        ]
        let payload: [String: Any] = [
            "model": model, "store": false, "reasoning": ["effort": effort.rawValue],
            "instructions": VoiceCommands.instructions,
            "input": [["role": "user", "content": input]],
            "text": ["format": ["type": "json_schema", "name": "voice_command", "strict": true,
                "schema": ["type": "object", "additionalProperties": false,
                           "properties": properties, "required": properties.keys.sorted()]]],
        ]
        var request = authorized("responses", token: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        try validate(response, data: data)
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard result.status == "completed" else { throw Failure.unavailable }
        return try JSONDecoder().decode(VoiceCommand.self, from: Data(nonempty(result.text).utf8))
    }

    static func transcribe(_ file: URL, language: String, key: String,
                           session: URLSession = .shared) async throws -> String {
        struct Transcript: Decodable { let text: String }
        let maximum = 25_000_000
        if (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > maximum { throw Failure.tooLarge }
        let audio = try Data(contentsOf: file, options: .mappedIfSafe)
        guard audio.count <= maximum else { throw Failure.tooLarge }
        let boundary = UUID().uuidString
        let code = language == "ru-RU" ? "ru" : "en"
        var body = Data()
        for (name, value) in [("model", "gpt-transcribe"), ("languages[]", code)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = authorized("audio/transcriptions", token: key)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: request, from: body)
        try validate(response, data: data)
        return try nonempty(JSONDecoder().decode(Transcript.self, from: data).text)
    }

    static func authorized(_ endpoint: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/" + endpoint)!, timeoutInterval: 90)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let code: String?
            let type: String?
        }
        let error: Detail
    }

    static func validate(_ response: URLResponse, data: Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        switch status {
        case 200..<300: return
        case 401, 403: throw Failure.unauthorized
        case 429:
            // Only use known identifiers. Server messages can contain private input.
            let detail = try? JSONDecoder().decode(ErrorResponse.self, from: data).error
            switch detail?.code ?? detail?.type {
            case "credit_balance_exhausted": throw Failure.creditBalance
            case "organization_spend_limit_exceeded": throw Failure.organizationBudget
            case "project_spend_limit_exceeded": throw Failure.projectBudget
            case "api_key_spend_limit_exceeded": throw Failure.keyBudget
            case "organization_usage_limit_exceeded", "insufficient_quota": throw Failure.quota
            case "rate_limit_exceeded", "rate_limit_error", "slow_down": throw Failure.rateLimit
            default: throw Failure.unknownLimit
            }
        default: throw Failure.unavailable
        }
    }

    static func nonempty(_ value: String) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return text
    }
}
