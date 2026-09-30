import Foundation

/// Downloads one file with progress. `URLSession`'s async `download` API does
/// not report progress, so this wraps the delegate form.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    enum DownloadError: LocalizedError {
        case http(Int, URL)

        var errorDescription: String? {
            switch self {
            case let .http(code, url): return "Download of \(url.lastPathComponent) failed with HTTP \(code)."
            }
        }
    }

    private let destinationFolder: URL
    private let fileName: String?
    private let progress: (Double?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var lastPercent = -1

    private init(destinationFolder: URL, fileName: String?, progress: @escaping (Double?) -> Void) {
        self.destinationFolder = destinationFolder
        self.fileName = fileName
        self.progress = progress
    }

    /// Saves `url` into `folder` as `fileName` (or the server's suggested name)
    /// and returns the file.
    static func download(_ url: URL, into folder: URL, as fileName: String? = nil,
                         progress: @escaping (Double?) -> Void) async throws -> URL {
        let downloader = Downloader(destinationFolder: folder, fileName: fileName, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: downloader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("SuperApp", forHTTPHeaderField: "User-Agent")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                downloader.continuation = continuation
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return progress(nil) }
        // Called for every chunk; pass on whole-percent changes only.
        let percent = Int(Double(totalBytesWritten) * 100 / Double(totalBytesExpectedToWrite))
        guard percent != lastPercent else { return }
        lastPercent = percent
        progress(Double(percent) / 100)
    }

    /// The temporary file is deleted as soon as this returns, so it has to be
    /// moved here rather than in the completion handler.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw DownloadError.http(http.statusCode, downloadTask.originalRequest?.url ?? location)
            }
            let name = fileName
                ?? downloadTask.response?.suggestedFilename
                ?? downloadTask.originalRequest?.url?.lastPathComponent
                ?? "download"
            let destination = destinationFolder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            result = .success(destination)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: Result<URL, Error> = error.map { .failure($0) }
            ?? result
            ?? .failure(URLError(.unknown))
        continuation?.resume(with: outcome)
        continuation = nil
    }
}
