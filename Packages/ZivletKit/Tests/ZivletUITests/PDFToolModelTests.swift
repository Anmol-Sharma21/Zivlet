import Foundation
import Testing
import ZivletCore
import ZivletRuntime
import ZivletSettings

@testable import ZivletUI

@MainActor
enum PDFToolFixtures {
    static func url(_ name: String) -> URL { URL(filePath: "/tmp/\(name)") }

    static func open(_ pages: Int, fields: Bool = false, signed: Bool = false) -> PDFFileFacts {
        .read(pages: pages, hasFields: fields, isSigned: signed)
    }

    static func compress(_ facts: [PDFFileFacts], remembered: CompressOptions = .defaults) -> CompressPDFModel {
        CompressPDFModel(files: urls(facts), remembered: remembered, decimalSeparator: ".").with(facts: facts)
    }

    static func split(_ facts: [PDFFileFacts], remembered: SplitOptions = .defaults) -> SplitPDFModel {
        SplitPDFModel(files: urls(facts), remembered: remembered).with(facts: facts)
    }

    static func merge(_ facts: [PDFFileFacts]) -> MergePDFModel {
        MergePDFModel(files: urls(facts)).with(facts: facts)
    }

    static func urls(_ facts: [PDFFileFacts]) -> [URL] { facts.indices.map { url("File \($0 + 1).pdf") } }
}

@Suite("The Compress PDF window's model")
@MainActor
struct CompressPDFModelTests {
    private typealias Make = PDFToolFixtures

    @Test func aPlainFileStartsWithTheRememberedLevelAndNoCaption() {
        let model = Make.compress([Make.open(3)], remembered: CompressOptions(pdfLevel: .strong, fitMB: nil))
        #expect(model.level == .strong)
        #expect(model.captions == [])
        #expect(model.window.title == "Compress PDF")
        #expect(model.window.fileLine == "File 1.pdf")
        #expect(model.window.apply == .enabled(label: "Compress"))
        #expect(model.request == PDFToolRequest(files: [Make.url("File 1.pdf")], spec: .compress(.strong)))
    }

    @Test func formFieldsChooseLosslessFirstAndALossyLevelSaysWhatItMayBreak() {
        let model = Make.compress([Make.open(1, fields: true)])
        #expect(model.level == .lossless)
        #expect(model.captions == ["This PDF has form fields. Lossless keeps them working."])
        let lossy = model.choosing(.balanced)
        #expect(lossy.captions == ["Form fields may stop working."])
        #expect(lossy.request?.spec == .compress(.balanced))
    }

    /// No level keeps a signature valid, so none may sound as if it did.
    @Test(arguments: CompressOptions.Level.allCases)
    func aSignedFileIsToldItsSignatureEndsOnEveryLevel(_ level: CompressOptions.Level) {
        let model = Make.compress([Make.open(1, signed: true)]).choosing(level)
        #expect(model.captions == ["Its digital signature won't be valid in the new file."])
    }

    @Test func aSignedFileStartsWithLossless() {
        #expect(Make.compress([Make.open(1, signed: true)]).level == .lossless)
    }

    /// What is behind a password is unknown, and Balanced is chosen all the same: whoever chooses must know.
    @Test(arguments: CompressOptions.Level.allCases)
    func aLockedFileIsToldThatItStaysLockedAndWasNotChecked(_ level: CompressOptions.Level) {
        let one = Make.compress([.locked]).choosing(level)
        #expect(
            one.captions == [
                "This PDF is locked, so it couldn't be checked for form fields or a signature.",
                "Stays locked with the same password.",
            ])
        let several = Make.compress([.locked, Make.open(2)]).choosing(level)
        #expect(
            several.captions == [
                "Locked PDFs couldn't be checked for form fields or signatures.",
                "Locked PDFs stay locked with the same passwords.",
            ])
    }

    @Test func severalFilesSaySomeOfThem() {
        let model = Make.compress([Make.open(1, fields: true), Make.open(1, signed: true)])
        #expect(
            model.captions == [
                "Some of these PDFs have form fields. Lossless keeps them working.",
                "Digital signatures won't be valid in the new files.",
            ])
        #expect(model.window.fileLine == "2 files")
        #expect(model.window.title == "Compress PDFs")
    }

    @Test func aLevelChosenBeforeTheFileIsReadStays() {
        let model = CompressPDFModel(files: [Make.url("a.pdf")], remembered: .defaults, decimalSeparator: ".")
            .choosing(.light).with(facts: [Make.open(1, fields: true)])
        #expect(model.level == .light)
    }

    @Test func nothingRunsWhileTheFilesAreBeingRead() {
        let model = CompressPDFModel(files: [Make.url("a.pdf")], remembered: .defaults, decimalSeparator: ".")
        #expect(model.window.isBusy && !model.window.canApply)
        #expect(model.request == nil)
        #expect(!model.with(facts: [Make.open(1)]).window.isBusy)
    }

    @Test(
        arguments: [("10", 10_000_000), ("1.5", 1_500_000), (" 0.25 ", 250_000), ("512", 512_000_000)]
            as [(String, Int64)])
    func aSizeInMegabytesIsTheLimit(_ text: String, _ bytes: Int64) {
        let model = Make.compress([Make.open(1)]).fitting(true).typing(text)
        #expect(model.request?.spec == .compress(.fitUnder(bytes: bytes)))
        #expect(model.window.apply == .enabled(label: "Compress"))
    }

    @Test(arguments: ["", "  ", "ten", "0", "-4", "1,5", "1.2.3", "1e3", "nan", "0.0001", "٣"])
    func anythingElseAsksForASize(_ text: String) {
        let model = Make.compress([Make.open(1)]).fitting(true).typing(text)
        #expect(model.window.apply.reason == "Type a size in MB, like 10.")
        #expect(model.request == nil)
    }

    @Test(arguments: ["513", "99999999999999999999"]) func aSizeAboveTheLimitSaysTheLimit(_ text: String) {
        let model = Make.compress([Make.open(1)]).fitting(true).typing(text)
        #expect(model.window.apply.reason == "Type 512 MB or less.")
    }

    @Test func theSizeIsTypedAsThisMacWritesNumbers() {
        let model = CompressPDFModel(
            files: [Make.url("a.pdf")], remembered: CompressOptions(pdfLevel: .light, fitMB: 2.5),
            decimalSeparator: ","
        ).with(facts: [Make.open(1)])
        #expect(model.fitText == "2,5")
        #expect(model.request?.spec == .compress(.fitUnder(bytes: 2_500_000)))
        #expect(model.typing("2.5").request == nil)
    }

    @Test func fittingUnderASizeMayBreakFormFields() {
        let model = Make.compress([Make.open(1, fields: true)]).fitting(true)
        #expect(model.captions == ["Form fields may stop working."])
    }

    @Test func aFileThatCannotBeReadSaysWhy() {
        let model = Make.compress([.refused(.unsupportedInput(.pdfDamaged))])
        #expect(model.window.apply.reason == "This PDF is damaged.")
        #expect(Make.compress([.refused(.unsupportedInput(.pdfDamaged)), Make.open(1)]).window.apply.isEnabled)
    }

    /// The level the window chose for a form is not the person's choice, so it is not remembered as one.
    @Test func onlyAChosenLevelIsRemembered() {
        let remembered = CompressOptions(pdfLevel: .strong, fitMB: nil)
        let model = Make.compress([Make.open(1, fields: true)], remembered: remembered)
        #expect(model.options == remembered)
        #expect(model.choosing(.light).options == CompressOptions(pdfLevel: .light, fitMB: nil))
        #expect(model.fitting(true).typing("4").options == CompressOptions(pdfLevel: .strong, fitMB: 4))
    }
}

@Suite("The Split PDF window's model")
@MainActor
struct SplitPDFModelTests {
    private typealias Make = PDFToolFixtures

    @Test(arguments: [
        (SplitOptions.Kind.everyPage, "63 files", SplitMode.everyPage), (.everyN, "16 files", .every(4)),
        (.oddEven, "2 files", .oddEven),
    ])
    func eachWayToSplitSaysHowManyFilesItMakes(_ kind: SplitOptions.Kind, _ caption: String, _ mode: SplitMode) {
        let model = Make.split([Make.open(63)], remembered: SplitOptions(kind: kind, n: 4))
        #expect(model.caption == caption)
        #expect(model.window.apply == .enabled(label: "Split"))
        #expect(model.request == PDFToolRequest(files: [Make.url("File 1.pdf")], spec: .split(mode)))
    }

    @Test func rangesCountTheirFilesAndAWrongOneIsTheReason() {
        let model = Make.split([Make.open(12)]).choosing(.ranges)
        #expect(model.window.apply.reason == "Type the pages to keep, like 1-3, 7, 10-end.")
        #expect(model.typing("1-3, 7, 10-end").caption == "3 files")
        #expect(model.typing("2-5").caption == "1 file")
        #expect(model.typing("1-3").request?.spec == .split(.ranges("1-3")))
        let past = model.typing("1-3, 14")
        #expect(past.window.apply.reason == "Page 14 is past the end: this PDF has 12 pages.")
        #expect(past.caption == nil && past.request == nil)
    }

    @Test func aFileOfOnePageSaysSo() {
        #expect(Make.split([Make.open(1)]).window.apply.reason == PageRangeError.singlePage.message)
    }

    /// Nothing but the writing of the ranges can be checked before the file is open.
    @Test func aLockedFileIsCheckedAsFarAsItCanBe() {
        let model = Make.split([.locked])
        #expect(model.caption == "Zivlet asks for the password next.")
        #expect(model.window.apply.isEnabled)
        #expect(model.choosing(.ranges).typing("1-3, 4000-end").window.apply.isEnabled)
        #expect(model.choosing(.ranges).typing("one").window.apply.reason == "“one” isn't a page or a range.")
        #expect(model.choosing(.ranges).window.apply.isEnabled == false)
    }

    /// Each file is its own job, so one that does not fit does not keep the others from running.
    @Test func severalFilesAddUpAndSayHowManyDoNotFit() {
        let model = Make.split([Make.open(3), Make.open(1), Make.open(4)])
        #expect(model.caption == "7 files · 1 PDF can't be split this way")
        #expect(model.request?.files.count == 3)
        let none = model.choosing(.ranges).typing("9")
        #expect(none.window.apply.reason == "Page 9 is past the end: this PDF has 3 pages.")
        let mixed = Make.split([Make.open(3), .locked])
        #expect(mixed.caption == "3 files · more from the locked PDF")
    }

    @Test func thePagesPerFileStayInReach() {
        let model = Make.split([Make.open(10)]).choosing(.everyN)
        #expect(model.stepRange == 2...9)
        #expect(model.stepping(to: 5).n == 5)
        #expect(model.stepping(to: 50).n == 9)
        #expect(model.stepping(to: 0).n == 2)
        #expect(Make.split([Make.open(2)]).stepRange == 2...2)
    }

    @Test func aRememberedNumberLargerThanTheFileIsBroughtIntoReach() {
        let model = Make.split([Make.open(5)], remembered: SplitOptions(kind: .everyN, n: 40))
        #expect(model.n == 4)
        #expect(model.caption == "2 files")
        #expect(
            model.options == SplitOptions(kind: .everyN, n: 40), "a shorter file does not change what is remembered")
    }

    @Test func theRangesAreNotRemembered() {
        let model = Make.split([Make.open(5)]).choosing(.ranges).typing("1-2")
        #expect(model.options == SplitOptions(kind: .ranges, n: SplitOptions.defaults.n))
    }

    @Test func nothingRunsWhileTheFileIsBeingRead() {
        let model = SplitPDFModel(files: [Make.url("a.pdf")], remembered: .defaults)
        #expect(model.window.isBusy && model.request == nil && model.caption == nil)
    }
}

@Suite("The Merge PDFs window's model")
@MainActor
struct MergePDFModelTests {
    private typealias Make = PDFToolFixtures

    private func names(_ model: MergePDFModel) -> [String] { model.rows.map(\.name) }

    @Test func rowsShowTheirPagesOrThatTheyAreLocked() {
        let model = Make.merge([Make.open(12), Make.open(1), .locked, .refused(.unsupportedInput(.pdfDamaged))])
        #expect(model.rows.map(\.detail) == ["12 pages", "1 page", "Locked", "Can't be read"])
        #expect(model.rows.map(\.isLocked) == [false, false, true, false])
        #expect(model.caption == "The first file's bookmarks and details are kept.")
        #expect(model.window.title == "Merge PDFs")
    }

    @Test func theOrderIsTheOrderOfTheMerge() {
        let model = Make.merge([Make.open(1), Make.open(2), Make.open(3)])
        #expect(model.window.apply == .enabled(label: "Merge"))
        let moved = model.movingUp(2)
        #expect(names(moved) == ["File 1.pdf", "File 3.pdf", "File 2.pdf"])
        let dragged = moved.moving(from: 0, to: 2)
        #expect(names(dragged) == ["File 3.pdf", "File 2.pdf", "File 1.pdf"])
        #expect(
            dragged.movingDown(0).request?.files.map(\.lastPathComponent) == ["File 2.pdf", "File 3.pdf", "File 1.pdf"])
        #expect(dragged.request?.spec == .merge(others: []))
    }

    @Test func theEndsOfTheListDoNotMoveFurther() {
        let model = Make.merge([Make.open(1), Make.open(2)])
        #expect(model.movingUp(0) == model && model.movingDown(1) == model)
        #expect(model.moving(from: 0, to: 9) == model.movingDown(0))
        #expect(model.moving(from: 7, to: 0) == model)
    }

    @Test func whatIsReadLaterFindsItsRowAfterAMove() {
        let model = MergePDFModel(files: [Make.url("a.pdf"), Make.url("b.pdf")]).movingDown(0)
            .with(facts: [Make.open(5), Make.open(7)])
        #expect(model.rows.map(\.name) == ["b.pdf", "a.pdf"])
        #expect(model.rows.map(\.detail) == ["7 pages", "5 pages"])
    }

    @Test func moreThanTenThousandPagesAreNotMerged() {
        #expect(Make.merge([Make.open(9_999), Make.open(1)]).window.apply.isEnabled)
        let model = Make.merge([Make.open(9_999), Make.open(2)])
        #expect(model.window.apply.reason == "Merge takes up to 10,000 pages.")
        #expect(model.request == nil)
    }

    @Test func moreThanAHundredFilesAreNotMerged() {
        let model = Make.merge(Array(repeating: Make.open(1), count: 101))
        #expect(model.window.apply.reason == "Merge takes 2 to 100 PDFs.")
    }

    @Test func aFileThatCannotBeReadIsNamed() {
        let model = Make.merge([Make.open(1), .refused(.unsupportedInput(.pdfDamaged))])
        #expect(model.window.apply.reason == "File 2.pdf: This PDF is damaged.")
    }

    @Test func nothingRunsWhileTheFilesAreBeingRead() {
        let model = MergePDFModel(files: [Make.url("a.pdf"), Make.url("b.pdf")])
        #expect(model.window.isBusy && model.request == nil)
        #expect(model.rows.map(\.detail) == ["", ""])
    }
}
