import CoreGraphics
import EngineTestSupport
import Foundation
import ImageIO
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// PDF to JPG and PNG: one picture per page at 300 DPI, several in a folder.
@Suite("PDF pages become pictures")
struct RenderTests {
    private let user = randomPassword("user")
    private let owner = randomPassword("owner")

    private func secret(_ text: String) -> JobSecret { JobSecret(utf8: text) }

    private struct Picture {
        let image: CGImage
        let dpi: Double?
        let type: String?
        let hasAlpha: Bool
    }

    private func picture(_ url: URL) throws -> Picture {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return Picture(
            image: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)),
            dpi: properties?[kCGImagePropertyDPIWidth] as? Double, type: CGImageSourceGetType(source) as String?,
            hasAlpha: properties?[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }

    /// The colour of the pixel at `x`, `y` (0…1 from the top left), as RGBA on a clear background.
    private func colour(_ image: CGImage, _ x: Double, _ y: Double) throws -> [UInt8] {
        let pixel = CGRect(x: x * Double(image.width), y: y * Double(image.height), width: 1, height: 1).integral
        let cut = try #require(image.cropping(to: pixel))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    /// Red, green, blue or neither, whatever JPEG did to the exact values.
    private func name(_ colour: [UInt8]) -> String {
        if colour[3] < 10 { return "clear" }
        switch (colour[0] > 128, colour[1] > 128, colour[2] > 128) {
        case (true, false, false): return "red"
        case (false, false, true): return "blue"
        case (true, true, true): return "white"
        default: return "other"
        }
    }

    @Test(arguments: [FormatID.jpg, .png])
    func threePagesFillAFolder(target: FormatID) async throws {
        let rig = try PDFToolRig(target: target)
        let source = try PDFFixtures.plain(in: rig.dir.url, name: "X.pdf", pages: 3)
        let seen = Mutex<[Double]>([])
        let sink = ProgressSink(interval: .zero) { progress in
            if let fraction = progress.fraction { seen.withLock { $0.append(fraction) } }
        }

        let (output, plan) = try await rig.run(
            .convert(target), source, context: ExecutionContext(progress: sink))

        #expect(output.url == rig.workspace.stagedFolder && output.itemCount == 3 && output.format == target)
        let names = try FileManager.default.contentsOfDirectory(atPath: output.url.path).sorted()
        #expect(names == (1...3).map { "Page 00\($0).\(target.rawValue)" } && plan.notes.isEmpty)
        #expect(output.byteCount == names.map { PDFEngine.size(of: output.url.appending(path: $0)) }.reduce(0, +))
        #expect(seen.withLock { $0 }.last == 1 && seen.withLock { $0.count } == 3)
        for name in names {
            let picture = try picture(output.url.appending(path: name))
            #expect(picture.image.width == 2550 && picture.image.height == 3300 && picture.dpi == 300)
            #expect(picture.type == (target == .jpg ? "public.jpeg" : "public.png"))
            #expect(picture.hasAlpha == (target == .png))
            #expect(picture.image.colorSpace?.name == CGColorSpace.sRGB)
        }
        #expect(try JSONDecoder().decode(ExecutionPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test(arguments: [(FormatID.jpg, "white"), (.png, "clear")])
    func onePageIsOneFileOnWhiteOrOnNothing(target: FormatID, paper: String) async throws {
        let rig = try PDFToolRig(target: target)
        let source = try PDFFixtures.marked(in: rig.dir.url)
        let output = try await rig.run(.convert(target), source).output
        #expect(output.url == rig.workspace.stagedFile && output.itemCount == nil)
        let image = try picture(output.url).image
        #expect(try name(colour(image, 0.1, 0.95)) == "red" && name(colour(image, 0.9, 0.05)) == paper)
    }

    /// The red square is at the page's bottom left, and turning the page clockwise takes it to the top left.
    @Test func aTurnedPageIsDrawnTurned() async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.marked(in: rig.dir.url, page: "/Rotate 90")
        let image = try picture(try await rig.run(.convert(.png), source).output.url).image
        #expect(image.width == 3300 && image.height == 2550)
        #expect(try name(colour(image, 0.05, 0.1)) == "red" && name(colour(image, 0.05, 0.9)) == "clear")
    }

    /// Only the crop box is the page; the red square lies outside this one, and the blue one at its bottom left.
    @Test func onlyTheCropBoxIsDrawn() async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.marked(in: rig.dir.url, page: "/CropBox [306 396 612 792]")
        let image = try picture(try await rig.run(.convert(.png), source).output.url).image
        #expect(image.width == 1275 && image.height == 1650)
        #expect(try name(colour(image, 0.1, 0.95)) == "blue")
    }

    /// A filled form or a stamp is part of what the page shows.
    @Test func annotationsAreDrawn() async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.sharing(.appearance, in: rig.dir.url)
        let output = try await rig.run(.convert(.png), source).output
        let image = try picture(output.url.appending(path: "Page 001.png")).image
        #expect(try name(colour(image, 0.2, 0.5)) == "red")
    }

    @Test func aHugePageIsScaledToTheLimit() async throws {
        let rig = try PDFToolRig(target: .jpg)
        let source = try PDFFixtures.marked(in: rig.dir.url, page: "/MediaBox [0 0 3000 2000]")
        let picture = try picture(try await rig.run(.convert(.jpg), source).output.url)
        #expect(picture.image.width == 4898 && picture.image.height == 3265)
        let dpi = try #require(picture.dpi)
        #expect(abs(dpi - 72 * 4898 / 3000) < 0.1)
    }

    @Test(arguments: ["typed", "other form"])
    func aLockedFileIsReadWithItsPassword(form: String) async throws {
        let rig = try PDFToolRig(target: .jpg)
        let password = form == "typed" ? user : "caf\u{E9}-\(user)"
        let source = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let r6 = try r6File(in: rig.dir.url, user: password)
        for (file, typed) in [(source, user), (r6, form == "typed" ? user : "cafe\u{301}-\(user)")] {
            let rig = try PDFToolRig(target: .jpg)
            let (output, plan) = try await rig.run(.convert(.jpg), file, JobSecrets(input: secret(typed)))
            #expect(output.itemCount == 2 && plan.notes == [.passwordRemoved])
            #expect(!holds(try JSONEncoder().encode(plan), typed))
            #expect(try rig.leftovers() == ["staged"])
        }
    }

    @Test func aPasswordIsAskedForAndChecked() async throws {
        let rig = try PDFToolRig(target: .jpg)
        let source = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        #expect(try await rig.refusal(.convert(.jpg), source) == .passwordRequired)
        #expect(
            try await rig.refusal(.convert(.jpg), source, JobSecrets(input: secret("not " + user))) == .wrongPassword)
        #expect(try rig.leftovers().isEmpty)
    }

    /// A page's picture is a copy of it.
    @Test func aFileThatMayNotBeCopiedNeedsItsOwnerPassword() async throws {
        let rig = try PDFToolRig(target: .jpg)
        let open = try PDFFixtures.restrictionsOnly(in: rig.dir.url, owner: owner)
        let locked = try r6File(
            in: rig.dir.url, user: user, owner: owner, permissions: R6Permissions(extract: false))
        #expect(try await rig.refusal(.convert(.jpg), open) == .permissionNeeded(.extract, input: 0))
        #expect(
            try await rig.refusal(.convert(.jpg), locked, JobSecrets(input: secret(user)))
                == .permissionNeeded(.extract, input: 0))
        #expect(
            try await rig.refusal(.convert(.jpg), open, JobSecrets(input: secret("not " + owner))) == .wrongPassword)
        for file in [open, locked] {
            let rig = try PDFToolRig(target: .jpg)
            #expect(try await rig.refusal(.convert(.jpg), file, JobSecrets(input: secret(owner))) == nil)
        }
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func moreThan500PagesAreRefused() async throws {
        let rig = try PDFToolRig(target: .jpg)
        let source = try PDFFixtures.manyPages(in: rig.dir.url, name: "X.pdf", pages: 501)
        #expect(try await rig.refusal(.convert(.jpg), source) == .unsupportedInput(.tooManyPages))
    }

    @Test(arguments: ["damaged", "certificate"])
    func aFileThatCannotBeReadSaysWhy(kind: String) async throws {
        let rig = try PDFToolRig(target: .jpg)
        let isDamaged = kind == "damaged"
        let handler = "<< /Filter /Adobe.PubSec /SubFilter /adbe.pkcs7.s5 /V 4 /R 4 /Length 128 >>"
        let source =
            isDamaged
            ? try rig.dir.file("X.pdf", "%PDF-1.7 nothing")
            : try PDFFixtures.raw(
                in: rig.dir.url, name: "X.pdf", objects: PDFFixtures.onePageObjects + [handler],
                trailer: "/Encrypt 5 0 R /ID [<00> <00>]")
        let refused = try await rig.refusal(.convert(.jpg), source)
        #expect(refused == (isDamaged ? .unsupportedInput(.pdfDamaged) : .unsupportedEncryption))
    }

    @Test func aCancelAfterPageTwoLeavesNothing() async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 20)
        let plan = try await rig.prepare(.convert(.png), source)
        let running = Mutex<Task<JobError?, Never>?>(nil)
        let seen = Mutex(0)
        let sink = ProgressSink(interval: .zero) { _ in
            let pages = seen.withLock { count in
                count += 1
                return count
            }
            if pages == 2 { running.withLock { $0?.cancel() } }
        }
        let started = AsyncStream<Void>.makeStream()
        let task = Task<JobError?, Never> {
            for await _ in started.stream { break }
            do throws(JobError) {
                _ = try await rig.engine.execute(plan, context: ExecutionContext(progress: sink))
                return nil
            } catch {
                return error
            }
        }
        running.withLock { $0 = task }
        started.continuation.yield()

        #expect(await task.value == .cancelled)
        #expect(seen.withLock { $0 } == 2)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: [1, 3])
    func aFullDiskLeavesNothing(pages: Int) async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: pages)
        let refused = try await rig.refusal(
            .convert(.png), source, context: ExecutionContext(outputByteLimit: 10_000))
        #expect(refused == .diskFull)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: ["missing", "extra", "smaller", "another format"])
    func verifyLooksAtEveryPicture(change: String) async throws {
        let rig = try PDFToolRig(target: .png)
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 3)
        let (output, plan) = try await rig.run(.convert(.png), source)
        let last = output.url.appending(path: "Page 003.png")
        if change != "extra" { try FileManager.default.removeItem(at: last) }
        switch change {
        case "missing": break
        case "extra": try Data("x".utf8).write(to: output.url.appending(path: "Page 004.png"))
        default:
            let other = try PDFToolRig(target: change == "smaller" ? .png : .jpg)
            let small = try PDFFixtures.marked(
                in: other.dir.url, page: change == "smaller" ? "/MediaBox [0 0 100 100]" : "")
            let picture = try await other.run(.convert(change == "smaller" ? .png : .jpg), small).output.url
            try FileManager.default.copyItem(at: picture, to: last)
        }
        var failed: (any Error)?
        do { try await rig.engine.verify(output, plan: plan, secrets: nil) } catch { failed = error }
        guard case .verificationFailed = failed as? JobError else {
            Issue.record("passed or failed otherwise: \(String(describing: failed))")
            return
        }
    }
}
