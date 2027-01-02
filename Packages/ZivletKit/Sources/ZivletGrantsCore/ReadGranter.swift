import Darwin
import Foundation
import ZivletIPC
import os

/// The grants helper's one job: read-only grants for files the app or the tool names. A plain bookmark
/// carries its maker's own rights, and the helper's sandbox lets it read and never write, so what it makes can't be
/// used to change a file. It opens none of them.
public struct ReadGranter: Sendable {
    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    public init() {}

    public func grants(for request: ReadGrantRequest) -> [FileGrant?] {
        guard request.paths.count <= ReadGrantRequest.maximumPaths else {
            Self.logger.error("Too many files in one question; none granted")
            return []
        }
        return request.paths.map(Self.grant)
    }

    private static func grant(for path: String) -> FileGrant? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(".."), access(path, R_OK) == 0 else {
            return nil
        }
        do {
            return try FileGrant(for: URL(fileURLWithPath: path))
        } catch {
            logger.error("No grant made: \((error as NSError).code, privacy: .public)")
            return nil
        }
    }
}
