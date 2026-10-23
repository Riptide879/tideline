import Foundation

struct ProcessResult {
    let status: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool { status == 0 }
    /// Both streams, for error messages: most tools explain themselves on stderr.
    var output: String {
        [stdout, stderr].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct ProcessError: LocalizedError {
    let command: String
    let result: ProcessResult

    var errorDescription: String? {
        let detail = result.output.split(separator: "\n").suffix(6).joined(separator: "\n")
        return "\(command) failed (exit \(result.status))" + (detail.isEmpty ? "" : ":\n\(detail)")
    }
}

/// Runs command-line tools off the main thread. Arguments are passed as an
/// array, never through a shell, so a file name can never become a command.
enum ProcessRunner {
    @discardableResult
    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                    input: String? = nil, check: Bool = true) async throws -> ProcessResult {
        let result = try await Task.detached(priority: .userInitiated) {
            try runSync(executable, arguments, environment: environment, input: input)
        }.value
        if check && !result.succeeded {
            throw ProcessError(command: URL(fileURLWithPath: executable).lastPathComponent, result: result)
        }
        return result
    }

    private static func runSync(_ executable: String, _ arguments: [String],
                                environment: [String: String]?, input: String?) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let inPipe = Pipe()
        process.standardInput = inPipe

        // Drain both pipes while the process runs; a chatty tool (brew) would
        // otherwise fill the pipe buffer and block forever.
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

        try process.run()
        if let input { inPipe.fileHandleForWriting.write(Data(input.utf8)) }
        try? inPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()

        return ProcessResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
