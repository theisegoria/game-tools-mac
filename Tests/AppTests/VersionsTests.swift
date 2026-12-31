import AppKit
import Foundation
import GTCore
import SwiftUI
import Testing
@testable import GTApp

@MainActor @Suite(.serialized) struct VersionsTests {
    private func mass(_ session: ProjectSession, _ id: String) async throws -> Double {
        try await until(10, "the editor follows") { session.editors[id].map { $0.base == session.records[id]?.sha256 } ?? true }
        return try session.mass(id)
    }

    @Test func keepGoBackAndUndo() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), id = try await session.importHaptic()
        let v = try #require(VersionsSession(asset: id, session: session))
        await v.read()
        #expect(v.isRead && v.versions.isEmpty && v.problem == nil && !v.canKeep)
        let before = try session.mass(id)
        v.name = "before the client call"
        #expect(await v.keep(), "\(v.problem ?? "")")
        #expect(v.name.isEmpty && v.versions.map(\.name) == ["before the client call"] && v.isCurrent(v.versions[0]))

        // Unsaved edits are part of what is kept.
        try session.edit(id, mass: before + 1)
        v.name = "heavier"
        #expect(await v.keep(), "\(v.problem ?? "")")
        #expect(session.unsaved.isEmpty && v.versions.map(\.name) == ["heavier", "before the client call"])
        #expect(v.versions[0].sha256 != v.versions[1].sha256)

        // Going back saves them first, so Undo finds them again.
        try session.edit(id, mass: before + 2)
        // The newest one is not what the person sees now, so the sheet offers to go back to it too.
        try await until(5, "the tab shows unsaved edits") { session.model.unsaved.contains(id) }
        #expect(!v.isCurrent(v.versions[0]))
        let steps = await session.store.history().count
        #expect(await v.goBack(to: v.versions[1]), "\(v.problem ?? "")")
        #expect(await session.store.history().count == steps + 2)
        #expect(v.isCurrent(v.versions[1]) && !v.isCurrent(v.versions[0]))
        #expect(try await mass(session, id) == before)
        #expect(await session.run("project.undo").ok)
        await session.refreshNow()
        #expect(try await mass(session, id) == before + 2)

        #expect(await v.remove(v.versions[1]))
        #expect(v.versions.map(\.name) == ["heavier"])
        v.close()
        await session.close()
    }

    @Test func problemsAreShownInTheSheet() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), id = try await session.importHaptic()
        let v = try #require(VersionsSession(asset: id, session: session))
        v.name = "a"
        #expect(await v.keep())
        v.name = "A"
        #expect(await !v.keep())
        // What was typed stays, to be corrected.
        #expect(v.problem != nil && v.name == "A" && v.versions.count == 1)

        let file = try #require(session.url(ofAsset: id)), outside = try Data(contentsOf: file) + Data("\n".utf8)
        try outside.write(to: file)
        #expect(await !v.goBack(to: v.versions[0]))
        #expect(v.problem != nil)
        #expect(try Data(contentsOf: file) == outside)
        v.close()
        await session.close()
    }

    @Test func aLinkedFileHasNoVersions() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), file = place.folder.appending(path: "Far.hapticrules")
        try FileManager.default.copyItem(at: examples.appending(path: "Sample.hapticrules"), to: file)
        #expect(await session.run("asset.link", input: ["file": .string(file.path)]).ok)
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        #expect(VersionsSession(asset: id, session: session) == nil && VersionsSession(asset: "nobody", session: session) == nil)
        await session.close()
    }

    /// It draws with and without versions. GT_PICTURES names a folder to look at them.
    @Test func theSheetDraws() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), photo = try place.picture().path
        #expect(await session.run("material.import", input: ["picture": .string(photo), "name": "Brick", "size": 64]).ok)
        await session.refreshNow()
        let v = try #require(VersionsSession(asset: session.model.assets.first?.id ?? "", session: session))
        await v.read()
        // A view that goes away stops the pictures, so both stay until the end.
        var hosts: [NSView] = []
        for name in ["", "before the client call"] {
            if !name.isEmpty {
                v.name = name; #expect(await v.keep())
                let kept = v.versions[0]
                #expect(await session.run("material.import", input: ["picture": .string(photo), "name": "Other", "size": 64, "preset": "stone"]).ok)
                let other = try await session.store.asset("Other"), staged = try await session.store.stagingFolder().appending(path: "x." + session.store.url(of: other).pathExtension)
                try FileManager.default.copyItem(at: session.store.url(of: other), to: staged)
                _ = try await session.store.replace(v.asset.id, staged: staged, origin: other.origin, caller: .hand)
                v.name = "a rougher one with a name so long that it needs a second line in this small sheet"
                #expect(await v.keep(), "\(v.problem ?? "")")
                await v.finishPictures()
                #expect(v.pictures[kept.sha256] != nil && v.pictures[v.versions[0].sha256] != nil && v.versions[0].sha256 != kept.sha256)
            }
            let host = NSHostingView(rootView: VersionsView(versions: v).frame(width: 540, height: 480))
            hosts.append(host)
            host.frame = CGRect(x: 0, y: 0, width: 540, height: 480)
            host.layoutSubtreeIfNeeded()
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            #expect(picture.pixelsWide >= 540 && hosts.count == (name.isEmpty ? 1 : 2))
            if let folder = ProcessInfo.processInfo.environment["GT_PICTURES"] {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "versions-\(name.isEmpty ? "empty" : "list").png"))
            }
        }
        v.close()
        await session.close()
    }
}
