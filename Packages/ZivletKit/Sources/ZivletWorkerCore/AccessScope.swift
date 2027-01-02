import Foundation
import Synchronization
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import os

/// The files one request may touch, open while it runs. Every grant must take effect or the request is
/// refused; `close` gives them all back.
final class AccessScope: Sendable {
    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    private let open: Mutex<[URL]>

    private init(_ open: [URL]) { self.open = Mutex(open) }

    static func open(_ access: WorkerAccess) throws(JobError) -> AccessScope {
        var started: [URL] = []
        for grant in access.reads + access.writes {
            guard let url = start(grant) else {
                started.forEach { $0.stopAccessingSecurityScopedResource() }
                logger.error("A file's access did not take effect; the request is refused")
                throw .workerAccessDenied
            }
            started.append(url)
        }
        #if DEBUG
            HostileRoles.see(access.reads)
        #endif
        if let folder = access.temporaryFolder {
            PrivateInput.useTemporaryFolder(URL(filePath: folder, directoryHint: .isDirectory))
        }
        return AccessScope(started)
    }

    func close() {
        let started = open.withLock { open in
            defer { open = [] }
            return open
        }
        started.forEach { $0.stopAccessingSecurityScopedResource() }
    }

    private static func start(_ grant: FileGrant) -> URL? {
        do {
            let url = try grant.resolved()
            if url.startAccessingSecurityScopedResource() { return url }
            logger.error("A grant was found and not honoured")
        } catch {
            logger.error("A grant leads nowhere: \((error as NSError).code, privacy: .public)")
        }
        return nil
    }
}
