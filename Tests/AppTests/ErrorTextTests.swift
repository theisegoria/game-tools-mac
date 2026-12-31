import Foundation
import GTCore
import Testing
@testable import GTApp

/// The errors and warnings of the core and the tools in the person's language.
@Suite struct ErrorTextTests {
    /// An error, because script/build.sh shows its whole text. The line names the file and the English text.
    struct Problem: Error, CustomStringConvertible {
        let line: String
        var description: String { "Run python3 script/error_texts.py --write and fill in Errors.xcstrings. \(line)" }
    }

    /// Fails when a new error in GTCore or GTModules has no Japanese text yet, and when a text loses a name.
    @Test func everyErrorHasAJapaneseText() async throws {
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../script/error_texts.py").standardizedFileURL
        let checked = try await launch(URL(filePath: "/usr/bin/python3"), [script.path])
        for line in checked.out.split(separator: "\n") { Issue.record(Problem(line: String(line))) }
        #expect(checked.code == 0)
    }

    /// Every text is in the built app, with every name of the English one in it.
    @Test func namesStayInEveryText() throws {
        let file = builtApp.appending(path: "Contents/Resources/ja.lproj/Errors.strings")
        let texts = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: String])
        let table = ErrorText.Table(texts)
        #expect(texts.count > 700 && table.texts.count == texts.count)
        #expect(texts.filter { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.isEmpty)
        for (form, pieces) in table.forms {
            var text = pieces[0]
            for i in 1..<pieces.count { text += "N\(i)" + pieces[i] }
            let words = try #require(ErrorText.translated(text, table), "\(form)")
            #expect(words != text && (1..<pieces.count).allSatisfy { words.contains("N\($0)") }, "\(form): \(words)")
            #expect(!words.contains("$@") && !words.contains("%@") && words.firstMatch(of: /\{\d\}/) == nil, "\(form): \(words)")
        }
        func say(_ text: String) -> String? { ErrorText.translated(text, table) }
        #expect(say("\"a:b\" can't be used as a name: it is too long.") == "“a:b”は名前に使えません：長すぎます。")
        #expect(say("There is no asset called Brick.") == "Brickという名前のアセットはありません。")
        #expect(say("Could not write Brick 2.png: the disk is full.") == "ディスクに空きがないため、Brick 2.pngの書き込みができませんでした。")
        #expect(say("Brick: The nmotion export has Y up, but the profile unreal asks for Z.") == nil)
        #expect(say("Run: the nmotion export has upAxis y, but the profile unreal asks for upAxis z. Its origin file says so too.")
                == "Run：nmotionの書き出しはupAxis yですが、プロファイルunrealはupAxis zを求めています。生成元のファイルにもそう記録されます。")
        // What is missing after a job is a part of the sentence that is translated too.
        #expect(say("The comparison with plain skinning is missing: the job was stopped") == "通常のスキニングとの比較がありません：ジョブが停止されました")
    }

    @Test func errorsAreInThePersonsLanguage() {
        let table = ErrorText.Table([
            "The file of %@ is missing: %@": "%2$@: no file for %1$@", "%@ does not exist.": "no %@", "%@ does not": "never this one",
            "\"%@\" can't be used as a name: %@": "{2} So not %1$@.", "it is too long.": "Too long.", "Same.": "Same.", "Could not %@ %@.": "%2$@: no {1}", "read": "reading",
        ])
        func say(_ text: String) -> String? { ErrorText.translated(text, table) }
        #expect(say("The file of Brick 100% is missing: Assets/a: b.ntex") == "Assets/a: b.ntex: no file for Brick 100%")
        #expect(say("%2$@ does not exist.") == "no %2$@" && say("{1} does not exist.") == "no {1}")
        #expect(say("\"A b\" can't be used as a name: it is too long.") == "Too long. So not A b.")
        #expect(say("\"A\" can't be used as a name: it is odd.") == "it is odd. So not A.")
        #expect(say("Brick: Slate does not exist.") == "no Brick: Slate" && say("Brick: it is too long.") == "Brick: Too long.")
        #expect(say("Something else.") == nil && say(" does not exist.") == nil && say("Same.") == nil)
        #expect(say("Could not read A.") == "A: no reading" && say("Could not eat A.") == "A: no eat" && say("read") == nil)
        #expect(tr("Not in the list.") == "Not in the list.")
    }
}
