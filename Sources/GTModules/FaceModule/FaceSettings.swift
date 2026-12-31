import FaceAnimationStudioKit
import Foundation
import GTCore

/// Settings by name: `intensity`, `emotion`, `language`, `gaze.pursuit`, `pose.E.jawOpen`, `sentenceText`.
enum FaceSettings {
    private static let gaze: [String: (WritableKeyPath<GazeSettings, Double> & Sendable, ClosedRange<Double>)] = [
        // The limits of face_gaze_init in the tool's face.c. Its own message only says "Invalid gaze settings."
        "pursuit": (\.pursuit, 1...180), "catchUp": (\.catchUp, 0.1...90), "headThreshold": (\.headThreshold, 0...90), "eyeLimit": (\.eyeLimit, 1...35),
        "dwell": (\.dwell, 0.05...60), "glanceProbability": (\.glanceProbability, 0...1), "salienceWeight": (\.salienceWeight, 0...10),
        "baseDuration": (\.baseDuration, 0.005...0.25), "peakSpeed": (\.peakSpeed, 50...2000),
    ]

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        switch name {
        case "emotion":
            let old = FaceModule.emotion(of: project)
            guard let i = Engine.emotions.firstIndex(of: text) else { throw badChoice(text, "an emotion", Engine.emotions) }
            if text != old { project["emotion"] = Double(i) }
            return .string(old)
        case "language":
            let old = project.language ?? "en"
            guard ["en", "ja"].contains(text) else { throw badChoice(text, "a language", ["en", "ja"]) }
            if text != old { project.language = text }
            return .string(old)
        case "sentenceText":
            guard let old = project.emotionText else {
                throw CommandError("usage.notUsed", "This face has no sentence text.", next: "Make it with face.create --sentences.")
            }
            guard let on = Bool(text) else { throw CommandError("usage.wrongType", "\(name) needs true or false, not \"\(text)\".") }
            project.emotionText?.enabled = on
            return .bool(old.enabled)
        default: break
        }
        if let control = Engine.controls.first(where: { $0.key == name }) {
            let old = project[name], value = try number(text, name, control.range, whole: control.step == 1)
            if value != old { project[name] = value }
            return .number(old)
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts[0] == "gaze" {
            guard let (path, range) = gaze[parts[1]] else { throw unknown(name, gaze.keys.sorted().map { "gaze." + $0 }) }
            guard project.gazeTargets != nil else {
                throw CommandError("usage.notUsed", "This face follows no targets, so \(name) has no effect.", next: "Make it with face.create --targets.")
            }
            var settings = project.gazeSettings ?? GazeSettings()
            let old = settings[keyPath: path]
            settings[keyPath: path] = try number(text, name, range)
            if settings[keyPath: path] != old { project.gazeSettings = settings }
            return .number(old)
        }
        if parts.count == 3, parts[0] == "pose" {
            let (viseme, channel) = (parts[1], parts[2])
            guard let usual = FaceStyle.defaults[viseme] else { throw badChoice(viseme, "a viseme", FaceStyle.visemes) }
            guard let i = FaceStyle.channels.firstIndex(of: channel) else { throw badChoice(channel, "a channel", FaceStyle.channels) }
            let edited = project.poseEdits?[viseme]?[channel], old = edited ?? usual[i]
            if text == "default" {
                if edited != nil {
                    project.poseEdits?[viseme]?[channel] = nil
                    if project.poseEdits?[viseme]?.isEmpty == true { project.poseEdits?[viseme] = nil }
                }
            } else {
                let value = try number(text, name, 0...1)
                if value != old { project.poseEdits = project.poseEdits ?? [:]; project.poseEdits![viseme, default: [:]][channel] = value }
            }
            return .number(old)
        }
        throw unknown(name, Engine.controls.map(\.key) + ["language", "sentenceText", "gaze.<field>", "pose.<viseme>.<channel>"])
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>, whole: Bool = false) throws -> Double {
        // Written the way it has to be typed, whatever this Mac's region is.
        let style = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
        guard let value = Double(text), value.isFinite, !whole || value == value.rounded() else {
            throw CommandError("usage.wrongType", "\(name) needs a \(whole ? "whole " : "")number, not \"\(text)\".", next: "Use \(range.lowerBound.formatted(style)) to \(range.upperBound.formatted(style)).")
        }
        guard range.contains(value) else {
            throw CommandError("usage.outOfRange", "\(name) must be \(range.lowerBound.formatted(style)) to \(range.upperBound.formatted(style)).", next: "Choose a value in that range.")
        }
        return value
    }

    private static func badChoice(_ text: String, _ what: String, _ choices: [String]) -> CommandError {
        CommandError("usage.badChoice", "\"\(text)\" is not \(what).", next: "Use one of: \(choices.joined(separator: ", ")).")
    }

    private static func unknown(_ name: String, _ choices: [String]) -> CommandError {
        CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: "Use one of: \(choices.joined(separator: ", ")).")
    }
}
