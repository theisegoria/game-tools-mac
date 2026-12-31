import Foundation
import GTCore
import HapticComposerKit

/// For project.export: the same files as haptic.render and haptic.export write. Nothing is played.
extension HapticModule: ExportingModule {
    public static let exporters = [AssetExporter(kind: kindID, formats: ["source", "s8", "tactilepattern", "tactiletrigger", "tactilelibrary"]) { request in
        let rules = try RuleFile(request.source).project
        if request.format == "source" { try request.copySource() } else {
            let session = try session(for: rules, request.asset, format: request.format)
            let output = request.folder.appending(path: "\(request.name).\(request.format)")
            do { try Engine.export(rules, as: request.format, to: output, reusing: session) } catch let error as CancellationError { throw error } catch {
                throw cannotRender(request.asset, error)
            }
        }
        // The rules are the person's own work, and only they know its terms.
        return ExportResult()
    }]
}
