import FaceAnimationStudioKit
import Foundation
import GTCore

/// Every file comes from the tool's own library.
extension FaceModule: ExportingModule {
    /// The mask animation, the track and its tables, and the style. The two sample heads are formats too, so that a profile can ask for one.
    static let formats = ["facetrack", "glb", "gltf", "csv", "json", "facestyle"]
    static let headFormats = ["s11", "sorrel"]

    public static let exporters = [AssetExporter(kind: kindID, formats: ["source"] + formats + headFormats) { request in
        let project = try FaceFile(request.source).project
        var licenses: [PartLicense] = []
        if request.format == "source" {
            try request.copySource()
        } else if let head = try FaceHead.named(request.format) {
            let name = "\(request.name)-\(request.format)"
            try write(project, request.asset, format: "glb", head: head, fit: head.fit, to: request.folder.appending(path: name + ".glb"))
            if head.needsCredit { try FileManager.default.copyItem(at: FaceHead.notice(), to: request.folder.appending(path: "\(name).\(S11Credit.noticeName)")) }
            licenses = head.licenses
        } else {
            try write(project, request.asset, format: request.format, to: request.folder.appending(path: "\(request.name).\(request.format)"))
        }
        // The line is the person's own, and only they know its terms.
        return ExportResult(licenses: licenses, data: convention(request.format))
    }]

    /// Head turns and gaze have Y up. The track has directions but no lengths.
    static func convention(_ format: String) -> DataConvention? { ["facetrack", "csv", "json"].contains(format) ? DataConvention(upAxis: .y) : nil }

    static func write(_ project: Project, _ asset: Asset, format: String, head: FaceHead? = nil, fit: S11Fit = .source, to url: URL) throws {
        do {
            if let head { try head.rig.export(project, to: url, fit: fit) }
            else if format == "facestyle" { try FaceStyle(project: project).save(to: url) }
            else { try Engine.export(project, as: format, to: url) }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("face.cannotExport", "\"\(asset.name)\" cannot be exported as \(format): \(error.localizedDescription)", next: "Run face.check on it.")
        }
    }
}
