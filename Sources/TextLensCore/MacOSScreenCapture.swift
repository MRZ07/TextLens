import CoreGraphics
import Foundation

public struct ScreenRecordingAccessRequired: LocalizedError {
    public init() {}

    public var errorDescription: String? {
        "Allow TextLens in Screen & System Audio Recording, then reopen TextLens and try again."
    }
}

public struct MacOSScreenCapture: ScreenCapturing {
    public init() {}

    public static var hasScreenRecordingAccess: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func captureRegion() async throws -> Data? {
        let files = FileManager.default
        let directory = files.temporaryDirectory
            .appendingPathComponent("TextLens-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("capture.png")
        let errorURL = directory.appendingPathComponent("stderr")
        // A file keeps the child from blocking on a full pipe while it is running.
        try Data().write(to: errorURL)
        let errorFile = try FileHandle(forWritingTo: errorURL)
        defer { try? errorFile.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-s", "-x", "-t", "png", outputURL.path]
        process.standardError = errorFile
        let execution = ScreenCaptureExecution(process: process)

        let status: Int32
        do {
            status = try await withTaskCancellationHandler {
                let status = try await execution.run()
                try Task.checkCancellation()
                return status
            } onCancel: {
                execution.cancel()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MacOSScreenCaptureError.couldNotStart(error.localizedDescription)
        }

        let hasImage = files.fileExists(atPath: outputURL.path)
        if (status != 0 || !hasImage), !Self.hasScreenRecordingAccess {
            throw ScreenRecordingAccessRequired()
        }
        guard status == 0 else {
            let errorOutput = (try? String(contentsOf: errorURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw MacOSScreenCaptureError.failed(status: status, details: errorOutput)
        }

        guard hasImage else {
            // screencapture exits successfully without producing a file when the user cancels.
            return nil
        }

        do {
            return try Data(contentsOf: outputURL)
        } catch {
            throw MacOSScreenCaptureError.couldNotReadImage(error.localizedDescription)
        }
    }
}

private final class ScreenCaptureExecution: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var isCancelled = false

    init(process: Process) {
        self.process = process
    }

    func run() async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                do {
                    guard !isCancelled else { throw CancellationError() }
                    process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if process.isRunning {
                process.terminate()
            }
        }
    }
}

private enum MacOSScreenCaptureError: LocalizedError {
    case couldNotStart(String)
    case failed(status: Int32, details: String)
    case couldNotReadImage(String)

    var errorDescription: String? {
        switch self {
        case .couldNotStart(let details):
            return "Could not start macOS screen capture. Confirm /usr/sbin/screencapture is available and try again. Details: \(details)"
        case .failed(let status, let details):
            let detailText = details.isEmpty ? "" : " Details: \(details)"
            return "macOS screen capture failed (exit code \(status)).\(detailText)"
        case .couldNotReadImage(let details):
            return "The selected screenshot was created but could not be read. Try capturing the region again. Details: \(details)"
        }
    }
}
