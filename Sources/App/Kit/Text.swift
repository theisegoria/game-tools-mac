import Foundation
import GTCore

/// Looks up text that is only known at run time, such as a command's summary or an error.
func tr(_ text: String) -> String {
    let found = ErrorText.look(text)
    return found == text ? ErrorText.translated(text) ?? text : found
}

/// The project log names its steps in English. This puts them in the person's language.
enum StepText {
    /// "Add Brick (agent)" in a menu.
    static func menu(_ step: ProjectStep) -> String {
        switch step.caller {
        case .hand: plain(step)
        case .agent: String(localized: "\(plain(step)) (agent)")
        case .cli: String(localized: "\(plain(step)) (command line)")
        }
    }

    /// Without who did it, for the log, which shows that beside the text.
    static func plain(_ step: ProjectStep) -> String {
        var name = step.name
        for ending in [" (agent)", " (command line)"] where step.caller != .hand && name.hasSuffix(ending) { name.removeLast(ending.count) }
        func rest(_ start: String) -> String? { name.hasPrefix(start) ? String(name.dropFirst(start.count)) : nil }
        if let asset = rest("Add ") { return String(localized: "Add \(asset)") }
        if let asset = rest("Link ") { return String(localized: "Link \(asset)") }
        if let asset = rest("Replace ") { return String(localized: "Change \(asset)") }
        if let asset = rest("Restore ") { return String(localized: "Restore \(asset)") }
        if let asset = rest("Remove ") { return String(localized: "Remove \(asset)") }
        if let asset = rest("Accept changes to ") { return String(localized: "Accept changes to \(asset)") }
        if let names = rest("Rename "), let to = names.range(of: " to ") {
            return String(localized: "Rename \(String(names[..<to.lowerBound])) to \(String(names[to.upperBound...]))")
        }
        return name
    }
}
