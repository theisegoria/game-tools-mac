import AppKit
import Foundation
import GTCore
import SwiftUI
import Testing
@testable import GTApp

/// The words and values in the forms made from the command list.
@MainActor struct FormTests {
    private func field(_ command: String, _ name: String) throws -> Field {
        try #require(AppState.registry.command(command)?.input.fields.first { $0.name == name })
    }

    @Test func shortFormsKeepTheirSpelling() {
        let labels = ["bvhRoot": "BVH root", "aoRadius": "AO radius", "gpuTiming": "GPU timing", "cpuReference": "CPU reference", "directx": "DirectX",
                      "glb": "GLB", "gltf": "glTF", "pc2": "PC2", "id": "ID", "driveSHA256": "Drive SHA-256", "meanPSNR": "Mean PSNR", "normalY": "Normal Y",
                      "from": "Copy from", "usedLearnedModel": "Used learned model"]
        for (key, label) in labels { #expect(AssetFacts.words(key) == label) }
        let words: Set = ["Ao", "Bvh", "Cpu", "Crc32", "Directx", "Fps", "Glb", "Gltf", "Gpu", "Id", "Json", "Obj", "Pc2", "Psnr", "Sha256", "Usd", "Uv"]
        for command in AppState.registry.commands {
            for field in command.input.fields + command.output.fields {
                let label = AssetFacts.words(field.name)
                #expect(words.isDisjoint(with: label.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }), "\(command.name): \(label)")
            }
        }
    }

    /// It needs no project. In a project's window it is a form like the others, and the sheet shows the whole answer.
    @Test func thePresetsAreShownInTheWindow() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        session.perform(.run("material.presets"))
        let presets = try #require(session.form)
        #expect(presets.isRead && presets.command.input.fields.isEmpty)
        await presets.run()
        let rows = CommandFormModel.rows(try #require(presets.answer).result)
        #expect(presets.problem == nil && rows.count > 5 && rows.contains { $0.1.contains("(red-brick)") }, "\(rows)")
        let shown = rows.map { $0.1.split(separator: "\n").count }.reduce(0, +)
        #expect(shown == presets.answer?.result["presets"]?.arrayValue?.count)
        await session.close()
    }

    @Test func everyFactHasARowWithItsName() {
        let answer: JSONValue = ["asset": "a1", "facts": ["clips": [["name": "Walk"]], "commercialUse": "yes", "generated": true, "controls": ["speed": 1]],
                                 "profile": ["name": "engine"], "progress": 0.5, "state": "outOfDate"]
        let rows = CommandFormModel.rows(answer) { $0 == "a1" ? "Walk" : $0 }
        func value(_ name: String) -> String? { rows.first { $0.0 == name }?.1 }
        #expect(value(tr("Asset")) == "Walk" && value(tr("Clips")) == "1")
        // A stored word and a switch say yes in the same way.
        #expect(value(tr("Commercial use")) == value(tr("Generated")) && value(tr("Generated")) != nil)
        #expect(value("\(tr("Profile")): \(tr("Name"))") == "engine")
        #expect(value(tr("State")) == String(localized: "Out of date") && value(tr("Progress")) == 0.5.formatted(.percent))
        #expect(rows.count == 7, "\(rows)")
        #expect(AssetFacts.text("2026-05-01T09:30:00Z", key: "sentAt")?.contains("T09") == false && AssetFacts.text("Plan Z", key: "name") == "Plan Z")
        #expect(AssetFacts.caption(["rules": []]) == "No rules" && AssetFacts.caption(["size": "2 × 2", "rules": []]) == "2 × 2")
        #expect(AssetFacts.text(0.0031, key: "loss") != AssetFacts.text(0, key: "loss"))
    }

    /// The inspector says how an asset was made in the words of the form.
    @Test func anOriginCanBeRead() throws {
        let command = try #require(AppState.registry.command("texture.train"))
        let fields = command.input.fields
        let choice = try #require(fields.first { if case .choice = $0.kind { true } else { false } }), number = try #require(fields.first { $0.kind == .number || $0.kind == .int })
        guard case .choice(let all) = choice.kind, let first = all.first else { return }
        let origin = Origin(command: command.name, settings: .object([choice.name: .string(first), number.name: .int(4), "material": "m1", "guide": "n2", "file": "/Users/Shared/Old/wall.png", "empty": ""]),
                            sources: [AssetSource(asset: "m1", sha256: "", role: "material")])
        let shown = AssetFacts.origin(origin, command: command) { ["m1": "Brick", "n2": "Slate"][$0] }
        #expect(shown.command == "texture.train" && shown.summary == tr(command.summary) && shown.roles == ["m1": tr("Material")])
        func value(_ label: String) -> String? { shown.settings.first { $0.label == label }?.value }
        #expect(value(CommandFormModel.label(choice)) == AssetFacts.capital(tr(first)))
        #expect(value(CommandFormModel.label(number)) != nil)
        #expect(value(tr(AssetFacts.words("guide"))) == "Slate" && value(tr(AssetFacts.words("file"))) == "wall.png")
        // The source has its own row, and an empty setting says nothing.
        #expect(shown.settings.count == 4, "\(shown.settings)")
        // A command that this version doesn't have still shows what the project knows.
        #expect(AssetFacts.origin(Origin(command: "old.make", settings: ["size": 256]), command: nil) { _ in nil }.settings.first?.value == "256 × 256")
        #expect(AssetFacts.capital("glTF") == "glTF" && AssetFacts.capital("valley") == "Valley")
    }

    @Test func aFieldLeftOutShowsWhatWillHappen() throws {
        #expect(CommandFormModel.unset(try field("motion.create", "bvhRoot")).contains("channel"))
        #expect(CommandFormModel.unset(try field("terrain.create", "size")).contains("257"))
        // Its default depends on the asset.
        #expect(CommandFormModel.unset(try field("skin.export", "format")) == String(localized: "Not set"))
        #expect(CommandFormModel.untouched(try field("cloth.export", "body")) == true)
        #expect(CommandFormModel.untouched(try field("cloth.export", "pushOut")) == false)
        #expect(CommandFormModel.untouched(try field("job.list", "active")) == false)
        #expect(CommandFormModel.untouched(try field("motion.train", "conditioned")) == nil)
    }

    @Test func everyWrongFieldSaysSoAndTheFirstOneGetsTheCursor() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        session.openForm("asset.rename")
        let form = try #require(session.form)
        #expect(await form.run() == false)
        #expect(Set(form.faults.keys) == ["asset", "name"] && form.stop?.field == "asset")
        form.text["name"] = ""
        #expect(form.faults.count == 2)
        // The mark goes when the field changes, and the other one stays.
        form.text["asset"] = "a1"
        #expect(Set(form.faults.keys) == ["name"] && form.problem != nil)
        let before = form.stop
        #expect(await form.run() == false)
        #expect(form.stop?.field == "name" && form.stop != before)
        #expect(await form.run() == false)
        #expect(form.stop?.attempt == 3)
        form.text["name"] = "Steps"
        #expect(form.faults.isEmpty && form.problem == nil)

        // An open form keeps what was typed when a menu asks for another.
        session.openForm("material.import")
        #expect(session.form === form && form.text["name"] == "Steps")
        session.form = nil
        session.openForm("material.import")
        let numbers = try #require(session.form)
        numbers.text = ["picture": "/nowhere/a.png", "size": "1.5", "roughness": "2", "tileMetres": "wide"]
        await numbers.check()
        #expect(Set(numbers.faults.keys) == ["size", "roughness", "tileMetres"] && numbers.stop?.field == "size")
        #expect(numbers.faults["roughness"]?.contains(1.formatted()) == true && numbers.answer == nil)
        await session.close()
    }

    /// Return is pressed in a window that is never shown.
    /// The hints show "0 – 1,000", so that must not be read as 1.
    @Test func numbersAreReadAsTheHintsWriteThem() throws {
        let english = Locale(identifier: "en_AU"), japanese = Locale(identifier: "ja_JP"), german = Locale(identifier: "de_DE")
        for locale in [english, japanese] {
            for (typed, value) in ["1,000": 1000, "4,096": 4096, "-1,234,567.5": -1_234_567.5, "0.5": 0.5, "0,5": 0.5, "1000": 1000] as [String: Double] {
                #expect(CommandFormModel.number(typed, locale: locale) == value, "\(typed)")
            }
        }
        for (typed, value) in ["1.000": 1000, "1.234,5": 1234.5, "1,000": 1, "0,5": 0.5, "0.5": 0.5] as [String: Double] {
            #expect(CommandFormModel.number(typed, locale: german) == value, "\(typed)")
        }
        #expect(CommandFormModel.number("x", locale: english) == nil && CommandFormModel.number("1,0,0", locale: english) == nil)
    }

    @Test func returnMovesTheCursorToTheMissingField() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        session.openForm("haptic.create")
        let form = try #require(session.form)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CommandForm(form: form))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        window.makeFirstResponder(nil)
        let press = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(window.performKeyEquivalent(with: press))
        for _ in 0..<40 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(form.faults.keys.first == "name")
        let editor = try #require(window.firstResponder as? NSTextView)
        // Typing goes into the field that was missing.
        editor.insertText("Steps", replacementRange: NSRange(location: NSNotFound, length: 0))
        for _ in 0..<40 where form.text["name"] != "Steps" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(form.text["name"] == "Steps" && form.faults.isEmpty)
        window.close()
        await session.close()
    }

    @Test func theHelpDoesNotRepeatTheLabel() throws {
        #expect(CommandFormModel.help(try field("material.inspect", "material")) == nil)
        #expect(CommandFormModel.help(try field("motion.create", "bvhScale")) != nil)
    }
}
