import Foundation

extension EngineProfile {
    /// The profiles every project can use: the ones that come with Game Tools and the shared ones. A project may add its own.
    public static func namesForEveryProject() -> [String] { names(in: [OwnerAddress.defaultStateFolder().appending(path: "Profiles"), shippedFolder].compactMap(\.self)) }

    /// Leaves out files that `find` would refuse.
    static func names(in folders: [URL]) -> [String] {
        var names = Set<String>()
        for folder in folders {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where file.hasSuffix(".json") {
                let name = String(file.dropLast(5))
                if (try? load(folder.appending(path: file)))?.profile.name == name { names.insert(name) }
            }
        }
        return names.sorted()
    }
}
