import Foundation

public struct ModuleDescriptor: Sendable, Hashable {
    public let id: String              // "material"; the first part of every command name
    public let name: String            // "Material Lab"
    public let symbol: String          // SF Symbol
    public let accent: UInt32          // 0xRRGGBB
    public let toolVersion: String
    public let license: String
    public let licenseNotes: [String]
    public init(id: String, name: String, symbol: String, accent: UInt32, toolVersion: String,
                license: String = "Apache-2.0", licenseNotes: [String] = []) {
        self.id = id; self.name = name; self.symbol = symbol; self.accent = accent
        self.toolVersion = toolVersion; self.license = license; self.licenseNotes = licenseNotes
    }
}

public struct AssetKind: Sendable {
    public let id: String              // "material"
    public let fileExtension: String   // "pbrmaterial"
    public let isFolder: Bool
    /// Reads the file and returns facts for the inspector. Never writes.
    public let inspect: @Sendable (URL) throws -> JSONValue
    /// PNG no larger than `maxPixel` on its long side, or nil when the kind has no picture.
    public let preview: @Sendable (URL, Int) throws -> Data?
    /// The part of the file that results depend on, without records such as its history. The same content always gives the same bytes.
    /// nil when the whole file counts. A result whose source changed only outside this part is still up to date.
    public let content: (@Sendable (URL) throws -> Data)?
    public init(id: String, fileExtension: String, isFolder: Bool, inspect: @escaping @Sendable (URL) throws -> JSONValue,
                preview: @escaping @Sendable (URL, Int) throws -> Data? = { _, _ in nil }, content: (@Sendable (URL) throws -> Data)? = nil) {
        self.id = id; self.fileExtension = fileExtension; self.isFolder = isFolder; self.inspect = inspect; self.preview = preview
        self.content = content
    }
}

/// The work behind a `.job` command. It runs inside `gametools worker`, never in the app.
public struct JobRunner: Sendable {
    public let command: String
    public let run: @Sendable (JobRun) async throws -> JobResult
    public init(command: String, run: @escaping @Sendable (JobRun) async throws -> JobResult) { self.command = command; self.run = run }
}

/// Turns a capture from a tool's iPhone app into one of the tool's assets. `asset.import` uses it for files with this ending.
public struct CaptureImporter: Sendable {
    public let fileExtension: String   // "groundscan"
    public let isFolder: Bool
    public let kind: String            // the asset kind it makes
    /// Reads the capture with the tool's own importer and checks, and writes the asset into the work folder. Gets the capture, the asset's name and
    /// that folder, which is thrown away afterwards. An error of the tool can be thrown as it is.
    public let make: @Sendable (URL, String, URL) async throws -> CaptureResult
    public init(fileExtension: String, isFolder: Bool, kind: String, make: @escaping @Sendable (URL, String, URL) async throws -> CaptureResult) {
        self.fileExtension = fileExtension; self.isFolder = isFolder; self.kind = kind; self.make = make
    }
}

public struct CaptureResult: Sendable {
    /// The new asset, directly inside the work folder.
    public let file: URL
    public let captureID: String
    /// What the asset's origin records besides the capture's file name and id. Nothing about the person or the phone.
    public let settings: [String: JSONValue]
    /// Always says what stays behind in the capture.
    public let warnings: [String]
    public init(file: URL, captureID: String, settings: [String: JSONValue] = [:], warnings: [String]) {
        self.file = file; self.captureID = captureID; self.settings = settings; self.warnings = warnings
    }
}

public protocol ToolModule: Sendable {
    static var descriptor: ModuleDescriptor { get }
    static var assetKinds: [AssetKind] { get }
    static var commands: [Command] { get }
    static var jobRunners: [JobRunner] { get }
    static var captures: [CaptureImporter] { get }
}
extension ToolModule {
    public static var jobRunners: [JobRunner] { [] }
    public static var captures: [CaptureImporter] { [] }
}
