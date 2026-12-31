import Foundation

/// An answer as short text for a terminal. Names and messages can come from a file or an agent, so codes that would hide, colour or
/// move text are replaced. `--json` has everything as it is.
struct HumanText {
    var out = "", err = ""

    init(_ answer: CommandAnswer) {
        for w in answer.warnings { err += "warning: \(Self.plain(w))\n" }
        if let e = answer.error {
            err += "error: \(Self.plain(e.message))\n"
            if let next = e.next { err += Self.plain(next) + "\n" }
            if let log = e.log { err += "Log: \(Self.plain(log))\n" }
            // A check that found faults also says what it found.
            out = Self.lines(answer.result)
            return
        }
        out = Self.lines(answer.result)
        if let job = answer.job, answer.result["id"] == nil { out += "job: \(job)\n" }
        for f in answer.outputs { out += "wrote \(Self.plain(f.path)) (\(Int64(f.size).formatted(.byteCount(style: .file))))\n" }
        if out.isEmpty { out = "Done.\n" }
    }

    private static func lines(_ value: JSONValue) -> String {
        guard case .object(let o) = value else { return value == .null ? "" : plain(value.shortText) + "\n" }
        var text = ""
        for key in o.keys.sorted() {
            let label = plain(key)
            switch o[key] {
            case nil, .null?, .object([:])?: continue
            case .array(let rows)? where rows.contains(where: { if case .object = $0 { true } else { false } }):
                text += "\(label):\n" + rows.map { "  " + row($0) + "\n" }.joined()
            case .array([])?: text += "\(label): none\n"
            case .object(let inner)? where inner["name"]?.stringValue != nil: text += "\(label): \(row(.object(inner)))\n"
            case let v?:
                let short = plain(v.shortText)
                if case .string = v { text += "\(label): \(short)\n" }
                else { text += "\(label): " + (short.count > 200 ? short.prefix(200) + "… (--json shows all)" : short) + "\n" }
            }
        }
        return text
    }

    /// One line: the name first, then the facts a person looks for. --json has everything.
    private static func row(_ value: JSONValue) -> String {
        guard case .object(let o) = value else { return inLine(value.shortText) }
        let first = ["id", "name", "command", "kind", "state", "message"].filter { $0 != "id" || o["name"] == nil }
        let known = first.compactMap { o[$0]?.shortText }.filter { !$0.isEmpty }
        return inLine(known.isEmpty ? value.shortText : known.joined(separator: "  "))
    }

    /// Text that may have several lines. The later ones are indented, so that none can pass for a line of its own.
    private static func plain(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { inLine(String($0)) }.joined(separator: "\n  ")
    }

    /// Text for one line. Joiners inside words and emoji stay; a tab becomes a space.
    static func inLine(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case _ where scalar == "\t": out.append(" ")
            case .format where scalar == "\u{200C}" || scalar == "\u{200D}": out.append(scalar)
            case .control, .format, .lineSeparator, .paragraphSeparator: out.append("\u{FFFD}")
            default: out.append(scalar)
            }
        }
        return String(out)
    }
}
