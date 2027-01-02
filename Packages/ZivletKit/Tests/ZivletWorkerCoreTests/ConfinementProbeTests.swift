import Darwin
import Foundation
import TestSupport
import Testing
import ZivletIPC

@testable import ZivletWorkerCore

/// The smoke run asks a sandboxed worker for these and expects refusals; here, with no sandbox, they must work, or a
/// refusal there would prove nothing.
@Suite("The hostile worker's attempts")
struct ConfinementProbeTests {
    @Test func eachWorksWhereNothingForbidsIt() throws {
        let dir = try TempDir()
        let input = try dir.file("in/input.txt")
        let other = try dir.file("in/other.txt")
        let staged = try dir.file("out/.zivlet-x/staged.txt")
        let home = try dir.folder("home")
        try dir.file("home/a.txt")
        let listener = try #require(Loopback())
        defer { close(listener.handle) }
        let report = ConfinementProbe(
            input: input, stagedFile: staged, linkTarget: home, foreign: [other], port: listener.port
        )
        .run(home: home.path, raisesLimit: false)
        // Tests have no grants helper to ask.
        #expect(Set(report.attempts.filter { !$0.value }.keys) == ["ask for a grant"])
        #expect(report.attempts.count == 18)
    }
}

private struct Loopback {
    let handle: Int32
    let port: UInt16

    init?() {
        handle = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let handle = self.handle
        let isListening = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(handle, $0, size) == 0 && listen(handle, 8) == 0 && getsockname(handle, $0, &size) == 0
            }
        }
        guard isListening else { return nil }
        port = UInt16(bigEndian: address.sin_port)
    }
}
