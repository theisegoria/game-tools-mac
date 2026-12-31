import Foundation

/// Named states of an asset: keep one, list them, go back to one.
extension ProjectModule {
    private static let assetField = Field("asset", .asset, "The asset's name or id", required: true, position: 0)
    private static let versionField = Field("version", .string, "The version's name or id", required: true, position: 1)
    private static let versionFields = [Field("id", .string, "The version's id"), Field("name", .string, "Its name"), Field("date", .string, "When it was kept"),
                                        Field("by", .string, "Who kept it: hand, cli or agent"), Field("sha256", .string, "The hash of its content"),
                                        Field("isCurrent", .bool, "The asset has this content now")]

    private static func facts(_ version: AssetVersion, _ asset: Asset) -> [String: JSONValue] {
        ["id": .string(version.id), "name": .string(version.name), "date": .string(version.date.formatted(.iso8601)), "by": .string(version.caller.rawValue),
         "sha256": .string(version.sha256), "isCurrent": .bool(version.sha256 == asset.sha256)]
    }

    private static func project(_ context: CommandContext) throws -> any VersioningProject {
        guard let project = try context.requireProject() as? any VersioningProject else { throw CommandError("version.unavailable", "This project can't keep versions.") }
        return project
    }

    static func versions(_ kinds: Kinds) -> [Command] { [
        Command(name: "asset.keep", summary: "Give the current state of an asset a name, to go back to it later",
                input: Schema([assetField, Field("name", .string, "What to call this state, such as \"before the client call\"", required: true, position: 1)]),
                output: Schema(versionFields), effect: .write) { input, context in
            let project = try project(context), asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let version = try await project.keepVersion(of: asset.id, name: input["name"]?.stringValue ?? "", caller: context.caller, dryRun: context.dryRun)
            return CommandOutput(.object(facts(version, asset)))
        },
        Command(name: "asset.versions", summary: "List the kept versions of an asset, newest first",
                input: Schema([assetField, Field("pictures", .bool, "Also make a small PNG picture of each", default: false)]),
                output: Schema([Field("versions", .list, "Each has: id, name, date, by, sha256, isCurrent, and picture with the full path of a PNG file when pictures were asked for and there is one")]),
                effect: .read) { input, context in
            let project = try project(context), asset = try await project.asset(input["asset"]?.stringValue ?? "")
            var rows: [JSONValue] = [], pictures: [OutputFile] = []
            for version in try await project.versions(of: asset.id) {
                var row = facts(version, asset)
                if input["pictures"]?.boolValue == true, !context.dryRun, let kind = kinds.kinds[version.kind],
                   let data = try? kind.preview(project.url(of: version), 512), let picture = try? Picture.fit(data, limit: 512) {
                    let file = try PreviewFiles.save(picture.png, label: "version", project)
                    row["picture"] = .string(project.root.appending(path: file.path).path(percentEncoded: false))
                    if !pictures.contains(file) { pictures.append(file) }
                }
                rows.append(.object(row))
            }
            return CommandOutput(["versions": .array(rows)], outputs: pictures)
        },
        Command(name: "asset.restore", summary: "Go back to a kept version of an asset. Undo brings the present state back",
                input: Schema([assetField, versionField]),
                output: Schema([Field("id", .string, "The asset's id"), Field("name", .string, "Its name"), Field("sha256", .string, "Its recorded hash"),
                                Field("state", .string, "Its state, such as current or outOfDate"), Field("version", .object, "The version it has now"),
                                Field("changed", .bool, "False when it was like that already")]),
                effect: .write) { input, context in
            let project = try project(context), asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let (now, version) = try await project.restoreVersion(input["version"]?.stringValue ?? "", of: asset.id, caller: context.caller, dryRun: context.dryRun)
            let isSame = version.sha256 == asset.sha256 && version.origin == asset.origin
            return CommandOutput(["id": .string(now.id), "name": .string(now.name), "sha256": .string(now.sha256), "state": .string(try await project.state(of: now).rawValue),
                                  "version": .object(facts(version, now)), "changed": .bool(!isSame)])
        },
        Command(name: "asset.forgetVersion", summary: "Remove a kept version of an asset. The asset stays as it is",
                input: Schema([assetField, versionField]), output: Schema(versionFields), effect: .write, approval: .unlessByHand) { input, context in
            let project = try project(context), asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let version = try await project.forgetVersion(input["version"]?.stringValue ?? "", of: asset.id, caller: context.caller, dryRun: context.dryRun)
            return CommandOutput(.object(facts(version, asset)))
        },
    ] }
}
