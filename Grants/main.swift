import Darwin
import Dispatch
import Foundation
import ZivletGrantsCore
import ZivletIPC
import os

// ZivletGrants: a small sandboxed XPC service that makes read-only grants for the files a job reads, so that
// the sandboxed worker can open them and can't change them. Its sandbox reads files and writes none; it has no network,
// starts no process, and parses nothing but paths.

let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
let isConfined = ProcessConfinement.isSandboxed && ProcessConfinement.forbidNewProcesses()
if !isConfined { logger.fault("The grants helper is not sandboxed; it makes no grants") }

let listener: AnyObject
do {
    listener = try GrantsXPCHost.listen(
        isConfined: isConfined, requirement: WorkerPeerPolicy.callers(own: .current()))
} catch {
    logger.error("The grants listener did not start: \(String(describing: error), privacy: .private)")
    exit(1)
}
withExtendedLifetime(listener) { dispatchMain() }
