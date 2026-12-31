import Foundation
import GTCore
import MaterialLabCore
import MaterialLabKit

/// Material Lab: a picture becomes a full material. Works only on project files, never on the app's own library.
public enum MaterialModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "material", name: "Material Lab", symbol: "square.stack.3d.up", accent: 0xC8743A,
        toolVersion: String(cString: PBRLabVersion()),
        licenseNotes: ["The learned normal model (MoGe-2) is for non-commercial use only. It is not included and never loaded."])

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: "pbrmaterial", isFolder: true,
                  inspect: { try MaterialFacts(bundle: $0).json },
                  preview: { try MaterialFacts(bundle: $0).preview(map: "albedo", maxPixel: $1) }),
    ]

    public static let commands = [importPicture, derive, inspect, preview, presets, export]

    static let kindID = "material"
    static let toolID = "material"

    /// Reads the files back, so the hash is what is really on disk.
    static func outputFile(_ url: URL, path: String) throws -> OutputFile {
        OutputFile(path: path, size: try byteCount(url), sha256: try FileHash.sha256(of: url))
    }

    static func byteCount(_ url: URL) throws -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isDirectory == true else { return values.fileSize ?? 0 }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        return files?.reduce(0) { sum, file in sum + (((file as? URL).flatMap { try? $0.resourceValues(forKeys: keys) }?.fileSize) ?? 0) } ?? 0
    }
}
