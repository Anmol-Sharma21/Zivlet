import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletWheelCore

@testable import ZivletFinderMenu

@Suite struct FinderInboxTests {
    private let dir: TempDir
    private let inbox: FinderInbox
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let selection = WheelSelection(
        mode: .convert, target: .convert(.jpg), urls: [URL(filePath: "/tmp/a.png")])

    init() throws {
        dir = try TempDir()
        inbox = FinderInbox(folder: dir.url.appending(path: "FinderMenu"))
    }

    private var requests: URL { dir.url.appending(path: "FinderMenu/requests") }

    @Test func aRequestArrivesOnce() throws {
        try inbox.send(selection, at: start)
        #expect(inbox.take(at: start.addingTimeInterval(1)) == [selection])
        #expect(inbox.take(at: start.addingTimeInterval(1)).isEmpty)
    }

    @Test func requestsArriveInOrder() throws {
        let second = WheelSelection(mode: .convert, target: .convert(.webp), urls: selection.urls)
        try inbox.send(second, at: start.addingTimeInterval(2))
        try inbox.send(selection, at: start)
        #expect(inbox.take(at: start.addingTimeInterval(3)) == [selection, second])
    }

    @Test(arguments: [-5.0, 61.0]) func anOldOrFutureRequestIsDropped(age: Double) throws {
        try inbox.send(selection, at: start)
        #expect(inbox.take(at: start.addingTimeInterval(age)).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: requests.path).isEmpty)
    }

    @Test func damagedRequestsAreRemoved() throws {
        try inbox.send(selection, at: start)
        try Data("{".utf8).write(to: requests.appending(path: "bad.json"))
        #expect(inbox.take(at: start) == [selection])
        #expect(try FileManager.default.contentsOfDirectory(atPath: requests.path).isEmpty)
    }

    @Test(arguments: [
        WheelSelection(mode: .convert, target: .convert(.jpg), urls: []),
        WheelSelection(mode: .tools, target: .convert(.jpg), urls: [URL(filePath: "/tmp/a.png")]),
        WheelSelection(mode: .convert, target: .convert(.jpg), urls: [URL(string: "https://example.com/a.png")!]),
    ]) func anInvalidSelectionIsDropped(bad: WheelSelection) throws {
        try inbox.send(bad, at: start)
        #expect(inbox.take(at: start).isEmpty)
    }

    @Test func aSelectionTheAppWouldRefuseForItsSizeIsNotSent() throws {
        let name = String(repeating: "a", count: 64)
        let urls = (0..<FinderInbox.maxBytes / name.count).map { URL(filePath: "/tmp/\(name)\($0)") }
        let big = WheelSelection(mode: .convert, target: .convert(.jpg), urls: urls)
        #expect(throws: FinderInboxError.tooManyItems) { try inbox.send(big, at: start) }
        #expect(inbox.take(at: start).isEmpty)
    }

    @Test func theStateRoundTrips() throws {
        #expect(inbox.state() == nil)
        let state = FinderMenuState(
            capabilities: CapabilitySnapshot(
                unavailableTargets: [.avif], availablePairs: [ConversionPair(source: .png, target: .jpg)]),
            tools: [.copyText])
        try inbox.publish(state)
        #expect(inbox.state() == state)
    }

    @Test func onlyThePersonCanReadTheRequests() throws {
        try inbox.send(selection, at: start)
        let mode = try FileManager.default.attributesOfItem(atPath: requests.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
