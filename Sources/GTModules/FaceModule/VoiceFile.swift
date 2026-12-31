import Foundation

/// Spots the voice files of NPCVoice, which Face Animation Studio cannot open yet. Its own message only asks for another format.
/// The editor compiles this file too.
enum VoiceFile {
    static let projectExtension = "npcproj"

    /// True for a WAV with 32-bit float samples, which is what NPCVoice saves.
    static func hasFloatSamples(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(4096))
        func tag(_ at: Int) -> String { String(decoding: head[at..<at + 4], as: UTF8.self) }
        func word(_ at: Int) -> Int { Int(head[at]) | Int(head[at + 1]) << 8 }
        guard head.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else { return false }
        var at = 12
        while at + 24 <= head.count {
            let size = word(at + 4) | word(at + 6) << 16
            guard tag(at) == "fmt " else { at += 8 + size + size % 2; continue }
            // 3 is float. 0xFFFE keeps the real format further on.
            let format = word(at + 8)
            return format == 3 || (format == 0xFFFE && size >= 40 && at + 34 <= head.count && word(at + 32) == 3)
        }
        return false
    }
}
