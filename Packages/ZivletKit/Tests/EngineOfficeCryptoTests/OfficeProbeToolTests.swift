import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import ZivletCore

@testable import EngineOfficeCrypto

/// `zivlet-office-probe` makes, locks and unlocks files for the smoke, the oracle and a person with Word.
@Suite("Office probe tool")
struct OfficeProbeToolTests {
    private let dir: TempDir
    private let password = UUID().uuidString + "-पास"

    init() throws { dir = try TempDir() }

    private func file(_ name: String) -> URL { dir.url.appending(path: name) }

    private func plain(_ name: String = "Report.docx", _ size: OOXMLFixtures.Size = .small) throws -> URL {
        try OOXMLFixtures.docx.package(size).write(to: file(name))
        return file(name)
    }

    private func run(_ arguments: String..., typing lines: [String]) throws -> ProbeTool.Answer {
        let answer = try ProbeTool.run(arguments, typing: lines)
        for line in lines { #expect(!answer.all.contains(line), "a password was printed") }
        return answer
    }

    @Test func makeFixturesWritesEveryFile() throws {
        let folder = file("inputs")
        let made = try run("make-fixtures", folder.path, typing: [password])
        #expect(made.status == 0, "\(made.errors)")
        let kinds = [
            "Report.docx": "plain", "Sheet.xlsx": "plain", "Deck.pptx": "plain", "Macro.docm": "plain",
            "Binary.xlsb": "plain", "Big.docx": "plain", "Legacy.docx": "standard", "IRM.docx": "irm",
        ]
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == Set(kinds.keys))
        for (name, kind) in kinds {
            #expect("\(OfficeProbe.classify(folder.appending(path: name)))" == kind, "\(name)")
        }
        #expect(try Data(contentsOf: folder.appending(path: "Big.docx")).count > 7_000_000)
        let legacy = try run(
            "check", folder.appending(path: "Legacy.docx").path, "--expect-plain",
            folder.appending(path: "Report.docx").path, typing: [password, password + "x"])
        #expect(legacy.status == 0, "\(legacy.all)")

        let again = try run("make-fixtures", folder.path, typing: [password])
        #expect(again.status == 1, "files that are there are not written over")
    }

    @Test func lockThenUnlockGivesTheFileBack() throws {
        let plain = try plain()
        let locked = try run("lock", plain.path, file("Locked.docx").path, typing: [password])
        #expect(locked.status == 0, "\(locked.errors)")
        #expect(OfficeProbe.classify(file("Locked.docx")) == .agile)
        let opened = try run("unlock", file("Locked.docx").path, file("Open.docx").path, typing: [password])
        #expect(opened.status == 0, "\(opened.errors)")
        #expect(try Data(contentsOf: file("Open.docx")) == Data(contentsOf: plain))
        let names = try Set(FileManager.default.contentsOfDirectory(atPath: dir.url.path))
        #expect(names == ["Report.docx", "Locked.docx", "Open.docx"], "nothing else is left")
    }

    /// The hash of a file made for a person to open in Office is the product's, not a quick one.
    @Test func aLockedFileHasTheProductsStrength() throws {
        _ = try run("lock", plain().path, file("Locked.docx").path, typing: [password])
        let reader = try CFBReader(mapping: file("Locked.docx"))
        guard case .agile(let descriptor) = try EncryptionInfoReader.read(reader.smallStream(at: ["EncryptionInfo"]))
        else {
            Issue.record("not an Agile file")
            return
        }
        #expect(descriptor.password.spinCount == 100_000)
    }

    @Test func aWrongPasswordLeavesNoFile() throws {
        _ = try run("lock", plain().path, file("Locked.docx").path, typing: [password])
        let refused = try run("unlock", file("Locked.docx").path, file("Open.docx").path, typing: [password + "x"])
        #expect(refused.status == 1 && refused.errors.contains("wrong"), "\(refused.errors)")
        #expect(!FileManager.default.fileExists(atPath: file("Open.docx").path))
    }

    @Test func anOutputThatIsThereIsKept() throws {
        try Data("mine".utf8).write(to: file("Locked.docx"))
        let refused = try run("lock", plain().path, file("Locked.docx").path, typing: [password])
        #expect(refused.status == 1)
        #expect(try Data(contentsOf: file("Locked.docx")) == Data("mine".utf8))
    }

    @Test func checkComparesTheContentAndTriesAWrongPassword() throws {
        let plain = try plain()
        let other = try self.plain("Other.docx", .tiny)
        let locked = file("Locked.docx")
        _ = try run("lock", plain.path, locked.path, typing: [password])
        let same = try run(
            "check", locked.path, "--expect-plain", plain.path, typing: [password, password + "x"])
        #expect(same.status == 0 && same.output.contains("content is the expected file: yes"), "\(same.all)")
        #expect(same.output.contains("wrong password refused: yes"))
        let different = try run(
            "check", locked.path, "--expect-plain", other.path, typing: [password, password + "x"])
        #expect(different.status == 1 && different.output.contains("content is the expected file: no"))
        // The "wrong" password is the right one here, so it is not refused, and that fails the check.
        let opens = try run("check", locked.path, "--expect-plain", plain.path, typing: [password, password])
        #expect(opens.status == 1 && opens.output.contains("wrong password refused: no"))
        let missing = try run("check", locked.path, "--expect-plain", plain.path, typing: [password])
        #expect(missing.status == 2, "both passwords are needed")
    }

    @Test(arguments: [[], ["lock", "one.docx"], ["check"], ["open", "a", "b"], ["make-fixtures"]])
    func otherCallsAreRefused(_ arguments: [String]) throws {
        let refused = try ProbeTool.run(arguments, typing: [])
        #expect(refused.status == 2 && refused.errors.contains("usage:") && refused.output.isEmpty)
    }

    // MARK: - In a terminal

    /// The terminal the tests use does show what is typed, unless a program turns that off.
    @Test func aTerminalEchoes() throws {
        let typed = "seen-" + UUID().uuidString
        let shown = try ProbeTool.inTerminal(
            ["/bin/sh", "-c", "printf 'Say: '; read answer"], typing: [("Say: ", typed)])
        #expect(shown.status == 0 && shown.output.contains(typed), "\(shown.output)")
    }

    @Test func aTypedPasswordIsNotShown() throws {
        let locked = file("Locked.docx").path
        let new = try ProbeTool.inTerminal(
            [ProbeTool.url.path, "lock", plain().path, locked],
            typing: [("New password: ", password), ("The same again: ", password)])
        #expect(new.status == 0 && !new.output.contains(password), "\(new.output)")
        let check = try ProbeTool.inTerminal(
            [ProbeTool.url.path, "check", locked], typing: [("Password: ", password)])
        #expect(check.status == 0 && check.output.contains("password opens it: yes"), "\(check.output)")
        #expect(!check.output.contains(password))
    }

    /// Typed twice, since a slip would look like a file that no program can open.
    @Test func twoDifferentNewPasswordsMakeNoFile() throws {
        let refused = try ProbeTool.inTerminal(
            [ProbeTool.url.path, "lock", plain().path, file("Locked.docx").path],
            typing: [("New password: ", password), ("The same again: ", password + "x")])
        #expect(refused.status == 2 && refused.output.contains("differ"), "\(refused.output)")
        #expect(!FileManager.default.fileExists(atPath: file("Locked.docx").path))
    }
}
