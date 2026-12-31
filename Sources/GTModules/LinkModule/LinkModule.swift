import Foundation
import GTCore

/// Studio Link: sends an asset to a development build of a game that runs on this Mac.
///
/// The seven studios have the same link. A sender puts a file and a ticket into a shared folder, and the game reads them
/// with one C header. There is no network. Every file and ticket here is written by the tool's own copy of `StudioLink`.
/// Nothing is trained or baked: a tool whose link sends such a result sends only a finished one.
///
/// Sending writes outside the project, so only a person does it by hand. The command line and agents ask first, each time.
public enum LinkModule: ModuleAwareModule {
    public static let descriptor = ModuleDescriptor(id: "link", name: "Studio Link", symbol: "paperplane", accent: 0x30B0C7, toolVersion: "1.0")
    public static let assetKinds: [AssetKind] = []
    /// The kinds of asset that link.send accepts, for a window that offers it only where it works.
    /// A motion project that asks for learned weights is still refused, because only its finished training has them.
    public static var kinds: Set<String> { Set(LinkSender.all.keys) }

    public static func commands(with modules: [any ToolModule.Type]) -> [Command] {
        var kinds: [String: AssetKind] = [:]
        for module in modules { for kind in module.assetKinds { kinds[kind.id] = kind } }
        return [send(kinds), status]
    }

    private static let channelField = Field("channel", .string, "The channel the game listens on", default: "preview")

    // MARK: Send

    private static func send(_ kinds: [String: AssetKind]) -> Command {
        Command(
            name: "link.send", summary: "Send an asset to a game that is running on this Mac",
            input: Schema([
                Field("asset", .asset, "The asset's name or id", required: true, position: 0),
                channelField,
                Field("id", .string, "The id the game knows it by. Otherwise the asset's name"),
                Field("format", .choice(LinkSender.formats), "What to send. Otherwise what the tool itself sends"),
                Field("changesPlay", .bool, "Allow a new terrain, which changes play and not only looks", default: false),
            ]),
            output: Schema([
                Field("channel", .string, "The channel"), Field("number", .int, "Its number in the channel, for link.status"),
                Field("id", .string, "The id the game sees"), Field("kind", .string, "The kind the game sees"), Field("tool", .string, "The tool named in the ticket"), Field("formatVersion", .int, "The version of that kind"),
                Field("bytes", .int, "Its size"), Field("crc32", .int, "The checksum in the ticket"), Field("sha256", .string, "The hash of what was written"),
                Field("authority", .string, "presentation, or simulation when it changes play"), Field("file", .string, "The full path of the file for the game"),
                Field("programs", .list, "Programs that have the channel open"),
            ]),
            effect: .write, approval: .unlessByHand
        ) { input, context in
            let project = try context.requireProject()
            // Only the kinds that a game can receive count, so a bake may have the name of its project.
            let given = input["format"]?.stringValue, all = LinkSender.all
            let fitting = all.filter { given == nil || $0.value.formats.contains(given!) }.keys.sorted()
            let asset: Asset, source: URL, state: AssetState
            do {
                (asset, source, state) = try await project.asset(input["asset"]?.stringValue, kinds: fitting, or: all.keys.sorted())
            } catch let error as CommandError where error.code == "usage.wrongKind" {
                throw try await cannotReceive(project.asset(input["asset"]?.stringValue ?? ""), project)
            }
            guard let sender = all[asset.kind] else { throw try await cannotReceive(asset, project) }
            let format = given ?? sender.formats[0]
            guard sender.formats.contains(format) else {
                throw CommandError("usage.badChoice", "\"\(asset.name)\" cannot be sent as \(format).", next: "Choose one of: \(sender.formats.joined(separator: ", ")).")
            }
            let channel = try LinkChannel(input["channel"]?.stringValue ?? "preview")
            let id = input["id"]?.stringValue ?? asset.name
            guard LinkChannel.isName(id) else {
                throw CommandError("usage.badName", "\"\(id)\" cannot be an id in a game. Use 1 to 64 of A-Z, a-z, 0-9, - and _.", next: "Pass --id with a name of your choice.")
            }

            guard state != .changedOutside else {
                throw CommandError("asset.changedOutside", "\(asset.name) was changed by another program.", next: "Run asset.accept first.")
            }
            var warnings = stateWarnings(asset, state)
            if format == LinkSender.changesPlay, input["changesPlay"]?.boolValue != true {
                let text = "A new terrain changes play, so only the program that runs the simulation may use it."
                guard context.dryRun else { throw CommandError("link.changesPlay", text, next: "Pass --changes-play, or --format terrain_scatter for the plants and rocks alone.") }
                warnings.append(text + " Without --dry-run, pass --changes-play.")
            }
            let isThere = try channel.exists()

            let programs = isThere ? channel.programs().map(JSONValue.string) : []
            do {
                _ = try kinds[asset.kind]?.inspect(source)
                if context.dryRun, try !sender.isQuick(source) {
                    warnings.append("\"\(asset.name)\" is large, so its size and checksum are only known once it is sent.")
                    return CommandOutput(["channel": .string(channel.name), "id": .string(id), "kind": .string(format), "programs": .array(programs)], warnings: warnings)
                }
            } catch { throw LinkChannel.failure(error, asset.name) }

            // The studios work in a private temporary folder too.
            let scratch = FileManager.default.temporaryDirectory.appending(path: "gametools-link-\(UUID().uuidString)", directoryHint: .isDirectory)
            try LinkChannel.makePrivate(scratch)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let file: URL
            do { file = try sender.prepare(source, format, scratch) } catch LinkSender.Unfinished.learned {
                throw try await cannotReceive(asset, project)
            } catch { throw LinkChannel.failure(error, asset.name) }

            let scatter = format == LinkSender.scatter
            if context.dryRun {
                // The same send into a channel of its own, so the size and checksum are the real ones.
                let root = scratch.appending(path: "root", directoryHint: .isDirectory)
                try LinkChannel.makePrivate(root)
                let ticket: LinkTicket
                do { ticket = try sender.deliver(file, channel.name, id, scatter, root) } catch { throw LinkChannel.failure(error, asset.name) }
                var facts = ticket.facts
                facts["channel"] = .string(channel.name)
                facts["programs"] = .array(programs)
                return CommandOutput(.object(facts), warnings: warnings)
            }

            guard channel.hasRoom(for: file) else { throw LinkChannel.diskFull }
            if isThere {
                try await channel.waitForTurn()
                try channel.checkUnanswered(kind: format, id: id)
            }
            let ticket: LinkTicket
            do { ticket = try sender.deliver(file, channel.name, id, scatter, LinkChannel.testRoot) } catch {
                throw channel.hasRoom(for: file) ? LinkChannel.failure(error, asset.name) : LinkChannel.diskFull
            }

            // Report what is on disk, not what was asked for.
            let sent = channel.folder.appending(path: ticket.path)
            guard let data = try? Data(contentsOf: sent, options: .alwaysMapped), data.count == ticket.bytes, LinkChannel.checksum(data) == ticket.crc32 else {
                throw CommandError("link.readBack", "\"\(asset.name)\" was sent, but the file for the game is not what was written.", next: "Send it again.")
            }
            let listeners = channel.programs()
            if listeners.isEmpty { warnings.append("No program has the channel \(channel.name) open. The asset waits there for a game.") }
            var facts = ticket.facts
            facts["channel"] = .string(channel.name)
            facts["number"] = .int(Int(clamping: ticket.seq))
            facts["file"] = .string(sent.path)
            facts["sha256"] = .string(try FileHash.sha256(of: sent))
            facts["programs"] = .array(listeners.map(JSONValue.string))
            return CommandOutput(.object(facts), warnings: warnings)
        }
    }

    /// Why this asset can't be sent: it is only the recipe of what a game gets, or the link has no such kind.
    private static func cannotReceive(_ asset: Asset, _ project: any ProjectAccess) async throws -> CommandError {
        if let result = LinkSender.results[asset.kind] {
            let finished = await project.assets().filter { a in a.kind == result.kind && a.origin?.sources.contains { $0.asset == asset.id } == true }.map(\.name).sorted()
            return CommandError("link.notFinished", "A game gets the finished result of \"\(asset.name)\". Nothing is trained or baked while sending.",
                                next: finished.isEmpty ? "Run \(result.command) first, then send its result." : "Send one of these: \(finished.joined(separator: ", ")).")
        }
        return CommandError("link.cannotReceive", "A game can't receive a \(asset.kind) over the live link yet.", next: "Use project.export to write files for the game's engine.")
    }

    // MARK: Status

    private static let status = Command(
        name: "link.status", summary: "Show what was last sent to a game, and whether the game took it",
        input: Schema([channelField, Field("number", .int, "The number from link.send. Otherwise the last one", range: 1...9_007_199_254_740_991)]),
        output: Schema([
            Field("channel", .string, "The channel"), Field("folder", .string, "Where the channel is on this Mac"),
            Field("programs", .list, "Programs that have the channel open. A game that listens is one of them"),
            Field("state", .string, "nothing, waiting, applied or rejected"), Field("message", .string, "The game's own words"),
            Field("sent", .object, "The ticket: its number, kind, id, size and checksum"), Field("sentAt", .string, "When it was sent"),
            Field("waiting", .int, "How many the game has not answered"),
        ]),
        effect: .read, needsProject: false
    ) { input, _ in
        let channel = try LinkChannel(input["channel"]?.stringValue ?? "preview")
        var result: [String: JSONValue] = ["channel": .string(channel.name), "folder": .string(channel.folder.path), "programs": [], "state": "nothing",
                                           "message": .null, "sent": .null, "sentAt": .null, "waiting": 0]
        guard try channel.exists() else {
            return CommandOutput(.object(result), warnings: ["There is no channel \(channel.name) yet. Sending makes it."])
        }
        result["programs"] = .array(channel.programs().map(JSONValue.string))
        let entries = try channel.entries()
        result["waiting"] = .int(entries.count { !channel.isAnswered($0.seq) })
        let asked = input["number"]?.intValue.map(UInt64.init)
        guard let seq = asked ?? entries.last?.seq else { return CommandOutput(.object(result)) }
        guard entries.contains(where: { $0.seq == seq }) else {
            throw CommandError("link.unknownNumber", "The channel \(channel.name) has no number \(seq). Only the last 32 of each asset are kept.", next: "Leave out --number to see the last one.")
        }
        let (ticket, date) = try channel.ticket(seq)
        var facts = ticket.facts
        facts["number"] = .int(Int(clamping: seq))
        result["sent"] = .object(facts)
        result["sentAt"] = .string(date.formatted(.iso8601))
        // An answer comes only after the game has used the asset or refused it. The link can't tell that a game has begun to read.
        let answer = try channel.answer(seq)
        result["state"] = .string(answer?.status ?? "waiting")
        result["message"] = answer.map { .string($0.message) } ?? .null
        return CommandOutput(.object(result))
    }
}
