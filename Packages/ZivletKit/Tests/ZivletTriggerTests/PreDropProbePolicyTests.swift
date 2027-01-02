import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore

@testable import ZivletTrigger

@Suite("What may be read while files are still being dragged")
struct PreDropProbePolicyTests {
    private let policy = PreDropProbePolicy(home: URL(fileURLWithPath: "/Users/me", isDirectory: true))

    private func allows(_ path: String) -> Bool { policy.allowsPath(URL(fileURLWithPath: path)) }

    @Test(arguments: [
        "/Users/me/a.pdf", "/Users/me/Projects/a.pdf", "/Users/me/Projects/Documents/a.pdf", "/users/ME/work/a.pdf",
        "/Users/me/Desktop files/a.pdf", "/Users/Shared/a.pdf", "/Users/Shared/x/y/a.pdf", "/Users/me/Public/a.pdf",
    ])
    func ordinaryFoldersAreRead(path: String) { #expect(allows(path)) }

    /// Reading in these asks the user for permission, or fetches from the network.
    @Test(arguments: [
        "/Users/me/Desktop/a.pdf", "/Users/me/Documents/a.pdf", "/Users/me/Downloads/x/a.pdf",
        "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.pdf", "/Users/me/Library/CloudStorage/Dropbox/a.pdf",
        "/Users/me/Library/Containers/x/a.pdf", "/Users/me/Pictures/a.pdf", "/Users/me/Movies/a.pdf",
        "/Users/me/Music/a.pdf", "/Users/me/.Trash/a.pdf", "/Users/me/.ssh/a.pdf", "/Volumes/USB/a.pdf",
        "/Volumes/Macintosh HD/Users/me/a.pdf", "/Network/a.pdf", "/Users/other/a.pdf", "/Users/meeting/a.pdf",
        "/Users/me", "/Users/Shared", "/", "/etc/a.pdf", "/Library/a.pdf", "/private/var/folders/x/a.pdf",
        "/Applications/A.app/Contents/a.pdf", "/Users/me/old/My.photoslibrary/originals/a.pdf",
    ])
    func protectedPlacesAreNever(path: String) { #expect(!allows(path)) }

    /// Other spellings of the same places, as the disk understands them.
    @Test(arguments: [
        "/Users/me/DOCUMENTS/a.pdf", "/Users/me/desktop/a.pdf", "/USERS/ME/Downloads/a.pdf",
        "/Users/me//Documents/a.pdf",
        "/Users/me/x/../Documents/a.pdf", "/Users/me/./Documents/a.pdf", "/Users/me/Projects/../../other/a.pdf",
        "/System/Volumes/Data/Users/me/Documents/a.pdf", "/System/Volumes/Data/Users/me/x/a.pdf",
        "/.vol/16777231/2/a.pdf", "/Users/Shared/../me/Documents/a.pdf", "/Users/me/De\u{17F}\u{212A}top/a.pdf",
        "/Users/me/Docu\u{200B}ments/a.pdf",
    ])
    func noSpellingGetsAround(path: String) {
        #expect(!allows(path))
        #expect(
            !policy.allowsPath(URL(string: "file://" + path.replacing(" ", with: "%20")) ?? URL(fileURLWithPath: "/")))
    }

    @Test func onlyFileURLsAreRead() throws {
        #expect(!policy.allowsPath(try #require(URL(string: "https://example.com/Users/me/a.pdf"))))
        #expect(!policy.allowsPath(try #require(URL(string: "smb://server/Users/me/a.pdf"))))
        #expect(!policy.allowsPath(try #require(URL(string: "file://server/Users/me/a.pdf"))))
        #expect(!policy.allowsPath(try #require(URL(string: "file:///Users/me/a%00.pdf"))))
    }

    @Test func aHomeThatIsNotAFolderOfItsOwnAllowsNothingInIt() {
        for home in ["/", "/Users", "/Volumes/Ext/me", "relative"] {
            let odd = PreDropProbePolicy(home: URL(fileURLWithPath: home, isDirectory: true))
            #expect(!odd.allowsPath(URL(fileURLWithPath: home + "/x/a.pdf")), "\(home)")
        }
    }

    private static let good = ProbeFacts(
        isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true, isDataless: false, isUbiquitous: false,
        size: 10)

    @Test func everyFactMustBeRight() {
        #expect(PreDropProbePolicy.allows(Self.good))
        let bad = [
            ProbeFacts(
                isRegularFile: false, isOnHomeVolume: true, isLocalVolume: true, isDataless: false, isUbiquitous: false,
                size: 1),
            ProbeFacts(
                isRegularFile: true, isOnHomeVolume: false, isLocalVolume: true, isDataless: false, isUbiquitous: false,
                size: 1),
            ProbeFacts(
                isRegularFile: true, isOnHomeVolume: true, isLocalVolume: false, isDataless: false, isUbiquitous: false,
                size: 1),
            ProbeFacts(
                isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true, isDataless: true, isUbiquitous: false,
                size: 1),
            ProbeFacts(
                isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true, isDataless: false, isUbiquitous: true,
                size: 1),
        ]
        for facts in bad { #expect(!PreDropProbePolicy.allows(facts), "\(facts)") }
    }
}

/// Remembers every touch, and that none was on the main thread.
private final class RecordingReader: ProbeFileReading {
    private let state = Mutex<(looked: [String], read: [String], onMain: Bool)>(([], [], false))
    private let facts: @Sendable (URL) -> ProbeFacts?
    private let bytes: [UInt8]

    init(bytes: [UInt8] = Array("PK\u{3}\u{4}".utf8), facts: @escaping @Sendable (URL) -> ProbeFacts?) {
        self.bytes = bytes
        self.facts = facts
    }

    var looked: [String] { state.withLock { $0.looked } }
    var read: [String] { state.withLock { $0.read } }
    var wasOnMain: Bool { state.withLock { $0.onMain } }

    func facts(of url: URL) -> ProbeFacts? {
        let isMain = pthread_main_np() != 0
        state.withLock {
            $0.looked.append(url.path)
            $0.onMain = $0.onMain || isMain
        }
        return facts(url)
    }

    func read(_ url: URL, head: Int, tail: Int) -> ProbeBytes? {
        let isMain = pthread_main_np() != 0
        state.withLock {
            $0.read.append(url.path)
            $0.onMain = $0.onMain || isMain
        }
        return ProbeBytes(head: Array(bytes.prefix(head)), tail: Array(bytes.suffix(tail)), size: Int64(bytes.count))
    }
}

@Suite("Reading hints before the drop")
struct ProtectLabelProbeTests {
    private static let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
    private static let good = ProbeFacts(
        isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true, isDataless: false, isUbiquitous: false,
        size: 10)

    private func items(_ paths: [String]) -> [ProbeItem] {
        paths.map { ProbeItem(url: URL(fileURLWithPath: $0), format: .docx) }
    }

    private func probe(_ reader: RecordingReader) -> ProtectLabelProbe {
        ProtectLabelProbe(policy: PreDropProbePolicy(home: Self.home), reader: reader)
    }

    @MainActor @Test func itReadsAllowedItemsOffTheMainThread() async {
        let reader = RecordingReader { _ in Self.good }
        let paths = (1...16).map { "/Users/me/work/\($0).docx" }
        #expect(await probe(reader).hints(for: items(paths)) == Array(repeating: .plain, count: 16))
        #expect(reader.read == paths && !reader.wasOnMain)
    }

    /// One item that stays unknown keeps the label as it is, so nothing else is worth touching.
    @Test func oneProtectedItemMeansNothingIsTouched() async {
        let reader = RecordingReader { _ in Self.good }
        #expect(await probe(reader).hints(for: items(["/Users/me/work/a.docx", "/Users/me/Documents/b.docx"])) == nil)
        #expect(reader.looked == [] && reader.read == [])
    }

    @Test func oneItemInTheCloudMeansNothingIsRead() async {
        let reader = RecordingReader { url in
            ProbeFacts(
                isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true,
                isDataless: url.lastPathComponent == "b.docx", isUbiquitous: false, size: 10)
        }
        #expect(await probe(reader).hints(for: items(["/Users/me/w/a.docx", "/Users/me/w/b.docx"])) == nil)
        #expect(reader.read == [])
        let gone = RecordingReader { _ in nil }
        #expect(await probe(gone).hints(for: items(["/Users/me/w/a.docx"])) == nil && gone.read == [])
    }

    @Test func tooManyItemsOrOnesWithoutAHintAreNotTouched() async {
        let reader = RecordingReader { _ in Self.good }
        let many = (1...17).map { "/Users/me/work/\($0).docx" }
        #expect(await probe(reader).hints(for: items(many)) == nil)
        #expect(await probe(reader).hints(for: []) == nil)
        let image = ProbeItem(url: URL(fileURLWithPath: "/Users/me/w/a.png"), format: .png)
        #expect(await probe(reader).hints(for: [image] + items(["/Users/me/w/a.docx"])) == nil)
        #expect(reader.looked == [] && reader.read == [])
    }

    @Test func aCancelledProbeStops() async {
        let reader = RecordingReader { _ in Self.good }
        let probe = probe(reader)
        let items = items(["/Users/me/w/a.docx"])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await probe.hints(for: items)
        }
        #expect(await task.value == nil && reader.read == [])
    }
}

/// The real reader, on a folder that stands in for the home folder.
@Suite("The reader that touches files before the drop")
struct SystemProbeReaderTests {
    private let dir: TempDir
    private let home: URL
    private let reader: SystemProbeReader

    init() throws {
        dir = try TempDir()
        // `O_NOFOLLOW_ANY` refuses /var, which is a link to /private/var.
        let real = try #require(realpath(dir.url.path, nil))
        defer { free(real) }
        home = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        reader = SystemProbeReader(home: home)
    }

    @Test func itReadsTheEndsOfAFile() throws {
        let file = home.appending(path: "a.bin")
        try Data((0..<1_000).map { UInt8($0 % 251) }).write(to: file)
        let facts = try #require(reader.facts(of: file))
        #expect(PreDropProbePolicy.allows(facts) && facts.size == 1_000)
        let bytes = try #require(reader.read(file, head: 3, tail: 2))
        #expect(bytes == ProbeBytes(head: [0, 1, 2], tail: [UInt8(998 % 251), UInt8(999 % 251)], size: 1_000))
        let small = try #require(reader.read(file, head: 5_000, tail: 5_000))
        #expect(small.head.count == 1_000 && small.tail.count == 1_000)
        #expect(reader.read(file, head: 65_000, tail: 65_000) == nil, "never more than the budget")
    }

    /// The path looked harmless; the link would lead to a protected place.
    @Test func itFollowsNoLinkAnywhereInThePath() throws {
        try dir.file("Documents/secret.pdf", "secret")
        let documents = home.appending(path: "Documents").path
        #expect(symlink(documents + "/secret.pdf", home.path + "/a.pdf") == 0)
        #expect(symlink(documents, home.path + "/work") == 0)
        for path in ["a.pdf", "work/secret.pdf"] {
            let url = home.appending(path: path)
            #expect(reader.facts(of: url).map(PreDropProbePolicy.allows) != true, "\(path)")
            #expect(reader.read(url, head: 4, tail: 4) == nil, "\(path)")
        }
    }

    @Test func onlyRegularFilesAreOpened() throws {
        #expect(mkfifo(home.path + "/pipe", 0o600) == 0)
        let pipe = home.appending(path: "pipe")
        #expect(reader.facts(of: pipe)?.isRegularFile == false)
        #expect(reader.read(pipe, head: 4, tail: 4) == nil, "and it does not wait for a writer")
        #expect(reader.read(home, head: 4, tail: 4) == nil)
        #expect(reader.facts(of: home.appending(path: "missing")) == nil)
    }

    @Test func anotherVolumeIsNotTheHomeVolume() throws {
        let other = SystemProbeReader(home: URL(fileURLWithPath: "/dev"))
        let file = home.appending(path: "a.bin")
        try Data([1]).write(to: file)
        #expect(other.facts(of: file) == nil)
        #expect(other.read(file, head: 1, tail: 0) == nil)
    }

    /// A network share can be mounted in an ordinary folder of the home folder, and asking a hung one anything never
    /// returns. So the mount table says no before the path is touched.
    @Test func aVolumeMountedInTheHomeFolderIsNotTouched() throws {
        let mount = home.appending(path: "work/share", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(.hfsPlus, image: home.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No disk image can be made here.")
        }
        let file = mount.appending(path: "a.bin")
        try Data([1]).write(to: file)
        #expect(reader.facts(of: file) == nil && reader.read(file, head: 1, tail: 0) == nil)
        let beside = home.appending(path: "work/b.bin")
        try Data([1]).write(to: beside)
        #expect(reader.facts(of: beside).map(PreDropProbePolicy.allows) == true)
    }

    /// The kernel itself refuses to fetch a file's contents while a hint is read, and only then.
    @Test func nothingIsFetchedWhileReading() {
        func policy() -> Int32 {
            getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        }
        let before = policy()
        let during = SystemProbeReader.withoutFetching { policy() }
        #expect(during == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        #expect(policy() == before)
    }

    /// Files other programs made: `zip -P` locks with ZipCrypto.
    @Test func aRealZIPTellsWhetherItIsLocked() async throws {
        try dir.file("work/a.txt", "hello")
        for (name, options) in [("plain.zip", []), ("locked.zip", ["-P", "secret"])] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = home.appending(path: "work")
            process.arguments = ["-q"] + options + [name, "a.txt"]
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        let window = try #require(EncryptionHint.window(for: .zip))
        for (name, expected) in [("plain.zip", EncryptionHint.plain), ("locked.zip", .encrypted)] {
            let bytes = try #require(
                reader.read(home.appending(path: "work/" + name), head: window.head, tail: window.tail))
            #expect(EncryptionHint.read(.zip, head: bytes.head, tail: bytes.tail, size: bytes.size) == expected)
        }
    }
}
