import Foundation

/// The speaker and timing belong to the local recording. Only the clip is sent.
enum MeetingSpeechClient {
    private struct Transcript: Decodable { let text: String }

    static func transcribe(_ audio: Data, language: String, key: String, session: URLSession,
                           permitsUpload: @escaping @Sendable () -> Bool) async throws -> String {
        try Task.checkCancellation()
        guard !audio.isEmpty else { throw CloudVoice.Failure.empty }
        guard audio.count <= 25_000_000 else { throw CloudVoice.Failure.tooLarge }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudVoice.Failure.unauthorized
        }

        let boundary = UUID().uuidString
        let body = multipart(audio, language: language, boundary: boundary)
        var request = CloudVoice.authorized("audio/transcriptions", token: key)
        request.httpMethod = "POST"
        request.timeoutInterval = 270
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var retried = false
        while true {
            try Task.checkCancellation()
            guard permitsUpload() else { throw CancellationError() }
            let (data, response) = try await session.upload(for: request, from: body)
            try Task.checkCancellation()
            do {
                try CloudVoice.validate(response, data: data)
            } catch CloudVoice.Failure.rateLimit {
                // Only a confirmed rejection is safe to resubmit. Never replay
                // a successful upload after decoding errors or ambiguous timeouts.
                guard !retried, let http = response as? HTTPURLResponse,
                      let value = http.value(forHTTPHeaderField: "Retry-After"),
                      let seconds = Double(value), (0...30).contains(seconds) else {
                    throw CloudVoice.Failure.rateLimit
                }
                retried = true
                try await Task.sleep(for: .seconds(seconds))
                continue
            }
            return try CloudVoice.nonempty(JSONDecoder().decode(Transcript.self, from: data).text)
        }
    }

    static func multipart(_ audio: Data, language: String, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", "gpt-transcribe")
        if let code = Locale(identifier: language).language.languageCode?.identifier,
           ["en", "ru"].contains(code) {
            field("languages[]", code)
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"part.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
