import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletRuntime

@Suite("EXTRACT: what a drop becomes") struct ExtractRequestTests {
    private let dir: TempDir
    private let factory: JobRequestFactory

    init() throws {
        dir = try TempDir()
        factory = JobRequestFactory(fallbackFolder: dir.url, downloads: dir.url)
    }

    private func names(_ request: JobRequest) -> [String] { request.inputs.map(\.fileName) }

    @Test func eachArchiveIsAJobBesideItself() throws {
        let files = try ["a.zip", "sub/b.tar.zst", "c.log.gz", "d.7z"].map { try dir.file($0) }
        let plan = factory.extractRequests(for: files)
        #expect(plan.rejections.isEmpty && plan.requests.map(names) == files.map { [$0.lastPathComponent] })
        #expect(plan.requests.map(\.input.format) == [.zip, .tzst, .gz, .sevenZ])
        #expect(plan.requests.allSatisfy { $0.operation == .extract(ExtractSpec()) })
        #expect(
            plan.requests.map(\.destination.path)
                == files.map { $0.deletingLastPathComponent().path })
    }

    @Test func thePartsOfASetAreOneJobInTheirOrder() throws {
        let drop = [
            "x.part10.rar", "a.zip", "X.part2.rar", "x.part1.rar", "other.part1.rar", "sub/x.part3.rar", "y.rar",
        ]
        let plan = factory.extractRequests(for: try drop.map { try dir.file($0) })
        #expect(
            plan.requests.map(names) == [
                ["x.part1.rar", "X.part2.rar", "x.part10.rar"], ["a.zip"], ["other.part1.rar"], ["x.part3.rar"],
                ["y.rar"],
            ])
        #expect(OutputNamer().outputFolder(for: try #require(plan.requests.first))?.stem == "x Extracted")
    }

    @Test func whatCannotBeExtractedSaysWhy() throws {
        let link = dir.url.appending(path: "link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try dir.file("real.zip"))
        let files = [
            try dir.file("a.jpg"), try dir.file("noname"), dir.url.appending(path: "gone.zip"), link,
            try dir.folder("f.zip"),
        ]
        let plan = factory.extractRequests(for: files)
        #expect(plan.requests.isEmpty && plan.rejections.map(\.url) == files)
        #expect(
            plan.rejections.map(\.error) == [
                .pairNotSupported(.jpg, .jpg), .unsupportedInput(.unknownFormat), .unsupportedInput(.unreadable),
                .unsupportedInput(.notAFile), .unsupportedInput(.notAFile),
            ])
    }

    @Test func aSetWithAPartThatCannotBeReadIsNotTried() throws {
        let plan = factory.extractRequests(for: [
            try dir.file("x.part1.rar"), dir.url.appending(path: "x.part2.rar"), try dir.file("x.part3.rar"),
        ])
        #expect(plan.requests.isEmpty && plan.rejections.map(\.url.lastPathComponent) == ["x.part2.rar"])
    }

    @Test(arguments: [
        ("a.part1.rar", "a", 1), ("A b.PART002.RAR", "A b", 2), ("a.b.part12.rar", "a.b", 12),
    ])
    func partNamesAreRead(name: String, base: String, part: Int) throws {
        let read = try #require(RARVolumeName(fileName: name))
        #expect(read.base == base && read.part == part)
    }

    @Test(arguments: [
        "a.rar", "a.part.rar", "a.part0.rar", "a.part1.zip", "part1.rar", "a.part+1.rar", "a.part1x.rar",
        "a.part\u{661}.rar", "a.part123456.rar", "a.r00",
    ])
    func otherNamesAreNoParts(name: String) { #expect(RARVolumeName(fileName: name) == nil) }
}
