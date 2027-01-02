import Foundation
import TestSupport
import Testing
import ZivletIPC

@testable import ZivletGrantsCore

@Suite("The grants helper")
struct ReadGranterTests {
    private func grants(_ paths: [String]) -> [FileGrant?] { ReadGranter().grants(for: ReadGrantRequest(paths: paths)) }

    @Test func filesAndFoldersGetOneEach() throws {
        let dir = try TempDir()
        let file = try dir.file("a.txt")
        #expect(grants([file.path, dir.url.path]).allSatisfy { $0 != nil })
    }

    @Test func whatIsMissingUnreadableOrNotAnAbsolutePathGetsNone() throws {
        let dir = try TempDir()
        let locked = try dir.file("locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let dotted = dir.url.path + "/../" + dir.url.lastPathComponent
        #expect(grants([dir.url.path + "/gone", locked.path, "a.txt", "", dotted]) == [nil, nil, nil, nil, nil])
    }

    @Test func tooManyPathsGetNoAnswer() {
        #expect(grants(Array(repeating: "/private/tmp", count: ReadGrantRequest.maximumPaths + 1)).isEmpty)
    }

    /// Only launchd hands out the service's name: started any other way, the helper says so and answers nobody.
    @Test func outsideItsServiceItDoesNotListen() {
        #expect(throws: (any Error).self) {
            try GrantsXPCHost.listen(
                isConfined: true, requirement: .caller(team: nil, identifiers: ["app.zivlet.Zivlet"]))
        }
    }
}
