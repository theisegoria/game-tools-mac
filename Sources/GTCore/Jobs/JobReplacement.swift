import Foundation

/// The asset that a job's result takes the place of, and the content it had when the job was asked for.
/// It has a file of its own in the job folder, so jobs without one are read as before, and what a person approves stays the request.
public struct JobReplacement: Sendable, Hashable, Codable {
    public let asset: String           // asset id
    public let sha256: String
    public init(asset: String, sha256: String) { self.asset = asset; self.sha256 = sha256 }
}

/// Jobs that can rebuild an asset in place.
public protocol ReplacingJobs: JobAccess {
    /// The same as `enqueue`, with the same approval. When the asset is no longer what `replacing` says, the result joins as a new asset.
    func enqueue(_ request: JobRequest, replacing: JobReplacement) async throws -> JobStatus
    /// nil for a job that makes a new asset.
    func replacement(of job: Int) async -> JobReplacement?
}

extension JobFolder {
    var replacement: JobReplacement? { try? read(Self.replacementFile) }
    static let replacementFile = "replaces.json"
}
