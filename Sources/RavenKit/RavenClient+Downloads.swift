import Foundation

extension RavenClient {
    /// A sent file on disk, with the origin and token rules of `data(at:)`. The answer is a temporary file that
    /// the caller moves or removes. Cancelling the task stops the transfer.
    public func download(_ path: String, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        try await http.download(at: path, progress: progress)
    }
}
