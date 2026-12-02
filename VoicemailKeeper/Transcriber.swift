import Foundation
import Speech

enum Transcriber {
    enum Failure: Error { case denied, unavailable, empty }

    static func transcribe(_ url: URL, format: AudioFormat) async throws -> String {
        guard await authorize() else { throw Failure.denied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw Failure.unavailable }
        var source = url
        var folder: URL?
        if format == .amr {
            let working = try VaultFiles.temporary()
            folder = working
            source = working.appendingPathComponent("Transcribe.caf")
            _ = try AMR.decode(url, to: source)
        }
        defer { if let folder { try? FileManager.default.removeItem(at: folder) } }
        let request = SFSpeechURLRecognitionRequest(url: source)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let text: String = try await withCheckedThrowingContinuation { continuation in
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal {
                    finished = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if let error {
                    finished = true
                    continuation.resume(throwing: error)
                }
            }
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.empty }
        return String(clean.prefix(4000))
    }

    private static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}
