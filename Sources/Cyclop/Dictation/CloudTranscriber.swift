import CyclopDictation
import Foundation

/// Dictation's use of the shared transcription client: one prompt, one model,
/// a wav file on disk.
final class CloudTranscriber {
    typealias Failure = AudioTranscriptionClient.Failure

    static var host: String {
        get { AudioTranscriptionClient.host }
        set { AudioTranscriptionClient.host = newValue }
    }

    static var isConfigured: Bool { AudioTranscriptionClient.isConfigured }

    private let client = AudioTranscriptionClient()

    /// Sends the take, and sends it once more if the first answer is late.
    ///
    /// Meetings do not hedge: their chunks are long, nobody is waiting on
    /// them, and a duplicate would burn a real share of the quota.
    func transcribe(wav url: URL) async throws -> String {
        let upload = try Self.upload(for: url)
        let client = client
        let delay = CloudTranscription.hedgeDelay(forSpeech: upload.seconds)
        return try await HedgedRequest.firstSuccess(backupAfter: delay, onBackup: { reason in
            switch reason {
            case .late:
                NSLog("Cyclop: no cloud answer after %.1fs, sending a backup request", delay)
            case .failed(let error):
                NSLog("Cyclop: cloud recognition failed (%@), retrying once", error.localizedDescription)
            }
        }) {
            try await client.transcribe(
                audio: upload.data,
                mimeType: upload.mimeType,
                prompt: CloudTranscription.prompt,
                model: CloudTranscription.defaultModel
            )
        }
    }

    private struct Upload {
        let data: Data
        let mimeType: String
        let seconds: Double
    }

    /// FLAC when it can be made, the wav itself when it cannot: a failed
    /// encode must not cost the dictation, only the speed-up.
    private static func upload(for url: URL) throws -> Upload {
        do {
            let flac = try FlacEncoder.encode(wav: url)
            return Upload(data: flac.data, mimeType: CloudTranscription.flacMimeType, seconds: flac.seconds)
        } catch {
            NSLog("Cyclop: FLAC encoding failed (%@), uploading the wav", error.localizedDescription)
            let wav = try Data(contentsOf: url)
            // 16 kHz mono 16-bit, as AudioRecorder writes it; only sizes the
            // hedge delay, so the header bytes do not matter.
            return Upload(data: wav, mimeType: CloudTranscription.wavMimeType, seconds: Double(wav.count) / 32_000)
        }
    }
}

/// The API tokens, kept in the keychain.
///
/// Stored per-account under one service so that reading them never prompts:
/// the items are created by this app and stay accessible while the Mac is
/// unlocked.
enum CloudCredentials {
    private static let service = "com.cyclop.app.dictation"

    /// For the proxy that serves the prompted cloud model.
    static var token: String {
        get {
            if let env = ProcessInfo.processInfo.environment["CYCLOP_CLOUD_TOKEN"], !env.isEmpty {
                return env
            }
            return read(account: "cloud-token")
        }
        set { write(newValue, account: "cloud-token") }
    }

    /// A Google AI Studio key for the live mode, which talks to Google
    /// directly — the proxy has no WebSocket passthrough to carry it.
    static var liveKey: String {
        get { read(account: "live-key") }
        set { write(newValue, account: "live-key") }
    }

    private static func read(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func write(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != read(account: account) else { return }

        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // Clearing the field must remove the item, not store an empty
        // string — otherwise `isConfigured` would keep saying yes.
        SecItemDelete(base as CFDictionary)
        guard !trimmed.isEmpty else { return }

        var attributes = base
        attributes[kSecValueData as String] = Data(trimmed.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            NSLog("Cyclop: could not store the %@ key (OSStatus %d)", account, status)
        }
    }
}
