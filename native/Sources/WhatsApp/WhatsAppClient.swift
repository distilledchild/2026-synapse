import Foundation
import Security
import CryptoKit
import Darwin

@MainActor protocol WhatsAppTransport: AnyObject {
    var onEvent: ((WhatsAppObject) -> Void)? { get set }
    func start() throws
    func request(_ object: WhatsAppObject) async throws -> WhatsAppObject
    func close() async
}

@MainActor final class WhatsAppClient: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var pending: [String: CheckedContinuation<WhatsAppObject, Error>] = [:]
    private var timers: [String: Task<Void, Never>] = [:]
    private let writer = DispatchQueue(label: "Synapse.WhatsApp.input")
    private let executable: URL
    private let verifyBundle: Bool
    private var epoch = 0
    init(executable: URL? = nil) {
        self.executable = executable ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SynapseWhatsApp")
        verifyBundle = executable == nil
    }
    func start() throws {
        guard process == nil else { return }
        if verifyBundle {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess,
                  let manifest = try? String(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/WhatsAppHelper.sha256"), encoding: .utf8),
                  let bytes = try? Data(contentsOf: executable, options: .mappedIfSafe),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == manifest.trimmingCharacters(in: .whitespacesAndNewlines) else { throw WhatsAppFailure.unavailable }
        }
        let child = Process(), stdin = Pipe(), stdout = Pipe()
        child.executableURL = executable
        child.standardInput = stdin; child.standardOutput = stdout; child.standardError = FileHandle.nullDevice
        // The database key and all private payloads travel through anonymous pipes.
        child.environment = ["PATH": "/usr/bin:/bin", "GOTRACEBACK": "none"]
        do { try child.run() } catch { throw WhatsAppFailure.unavailable }
        process = child; input = stdin.fileHandleForWriting
        epoch += 1; let token = epoch
        let reader = stdout.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            var bytes = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                buffer.append(contentsOf: bytes.prefix(count))
                guard buffer.count <= 32 * 1024 * 1024 else { break }
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                    guard let object = (try? JSONSerialization.jsonObject(with: line)) as? WhatsAppObject else { continue }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.epoch == token else { return }
                        self.receive(object)
                    }
                }
            }
            try? reader.close()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.epoch == token else { return }
                self.finish()
            }
        }
    }
    private func receive(_ object: WhatsAppObject) {
        if let id = object["id"] as? String, let continuation = pending.removeValue(forKey: id) {
            timers.removeValue(forKey: id)?.cancel()
            if object["ok"] as? Bool == true { continuation.resume(returning: object) }
            else { continuation.resume(throwing: WhatsAppFailure(rawValue: object["error"] as? String ?? "") ?? .unsupported) }
        } else if object["event"] != nil { onEvent?(object) }
    }
    func request(_ object: WhatsAppObject) async throws -> WhatsAppObject {
        guard let input, process?.isRunning == true else { throw WhatsAppFailure.closed }
        let id = UUID().uuidString
        var value = object; value["id"] = id
        guard let encoded = try? JSONSerialization.data(withJSONObject: value), encoded.count < 30 * 1024 * 1024 else { throw WhatsAppFailure.invalid }
        let data = encoded + Data([10])
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            timers[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.timers.removeValue(forKey: id)
                self.pending.removeValue(forKey: id)?.resume(throwing: WhatsAppFailure.timeout)
            }
            writer.async { [weak self] in
                do { try input.write(contentsOf: data) }
                catch { DispatchQueue.main.async { [weak self] in
                    self?.timers.removeValue(forKey: id)?.cancel()
                    self?.pending.removeValue(forKey: id)?.resume(throwing: WhatsAppFailure.closed)
                } }
            }
        }
    }
    private func finish() {
        process = nil; input = nil
        for task in timers.values { task.cancel() }; timers.removeAll()
        let waiting = pending; pending.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: WhatsAppFailure.closed) }
        onEvent?(["event": "state", "state": "disconnected"])
    }
    func close() async {
        guard let child = process else { return }
        // Closing stdin ends the helper; a bound prevents shutdown from hanging
        // behind a network request. SQLCipher recovers its encrypted journal.
        try? input?.close(); input = nil
        for _ in 0..<20 {
            if !child.isRunning { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if child.isRunning { child.terminate() }
        epoch += 1; finish()
    }
}
